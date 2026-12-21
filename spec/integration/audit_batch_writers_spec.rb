require "spec_helper"
require "support/competing_writers"

RSpec.describe "Audit batch writers", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  it "rolls back captured source writes when the batch fails inside a transaction" do
    Post.transaction do
      expect {
        PostAudit.batch_insert do
          Post.create!(title: "lost audit")
          raise "stop"
        end
      }.to raise_error("stop")
      expect(Post.count).to eq(0)
    end
  end

  it "selects maxima after nested writes and numbers repeated captured events in order" do
    post = Post.create!(title: "first")
    PostAudit.batch_insert do
      post.update!(title: "second")
      PostAudit.batch_insert([post], force: true)
      post.update!(title: "third")
    end
    expect(post.audits.order(:version).pluck(:version)).to eq([1, 2, 3, 4])
    expect(post.audits.updates.ascending.map { |row| row.audited_changes["title"] })
      .to eq([["first", "second"], nil, ["second", "third"]])
  end

  it "discards inner callbacks and explicit events on savepoint rollback" do
    post = Post.create!(title: "A")
    PostAudit.batch_insert do
      post.update!(title: "B")
      PostAudit.batch_insert do
        post.update!(title: "C")
        expect(PostAudit.batch_insert([post], force: true)).to eq(0)
        raise ActiveRecord::Rollback
      end
      post.reload.update!(title: "D")
    end
    expect(post.audits.ascending.map(&:version)).to eq([1, 2, 3])
    expect(post.audits.last.audited_changes["title"]).to eq(["B", "D"])
  end

  it "keeps the original capture active while another destination captures writes" do
    other_audit = Class.new(PostAudit)
    post = Post.create!(title: "A")
    PostAudit.batch_insert(context: {source: "outer"}) do
      post.update!(title: "B")
      other_audit.batch_insert { post.update!(title: "C") }
      preview = PostAudit.batch_insert_sql([post], force: true)
      expect(preview).not_to be_empty
    end
    expect(post.audits.ascending.map(&:new_attributes).pluck("title")).to eq(%w[A B C])
    expect(post.audits.last.audited_context).to eq("source" => "outer")
  end

  it "reads one maximum per page of captured integer identities" do
    reads = 0
    listener = ->(*args) { reads += 1 if args.last.fetch(:sql).match?(/MAX\(.*version/i) }
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
      PostAudit.batch_insert { 3.times { Post.create!(title: "captured") } }
    end
    expect(reads).to eq(1)
    expect(PostAudit.order(:auditable_id).pluck(:version)).to eq([1, 1, 1])
  end

  it "discards events rolled back to a savepoint without skipping a version" do
    post = Post.create!(title: "initial")
    PostAudit.batch_insert do
      Post.transaction(requires_new: true) do
        post.update!(title: "discarded")
        raise ActiveRecord::Rollback
      end
      post.reload.update!(title: "kept")
    end
    expect(post.audits.order(:version).pluck(:version)).to eq([1, 2])
    expect(post.audits.last.audited_changes["title"]).to eq(["initial", "kept"])
  end

  it "executes every separate insert with the original payload" do
    PostAudit.batch_insert(combine: false) do
      Post.create!(title: "one; two")
      Post.create!(title: "three")
    end
    expect(PostAudit.order(:id).map { |audit| audit.audited_changes["title"] }).to eq(["one; two", "three"])
  end

  it "keeps event filters and context when assigning versions after the block" do
    post = Post.create!(title: "initial")
    PostAudit.batch_insert(context: {source: "batch"}) do
      Post.with_audited_options(except: :body) do
        post.audit_context = {step: "first"}
        post.update!(title: "kept", body: "excluded")
      end
      post.update!(title: "last")
    end
    first, last = post.audits.order(:version).last(2)
    expect(first.audited_changes).to eq("title" => ["initial", "kept"])
    expect(first.audited_context).to eq("step" => "first", "source" => "batch")
    expect(last.audited_context).to eq("source" => "batch")
  end

  context "with PostgreSQL" do
    before { skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter? }

    include CompetingWriters

    it "reads committed versions even when the caller cached a previous SQL preview" do
      post = Post.create!(title: "first")
      PostAudit.cache do
        PostAudit.batch_insert_sql([post], force: true)
        competing_write { PostAudit.batch_insert([Post.find(post.id)], force: true) }.value
        PostAudit.batch_insert([post], force: true)
      end
      expect(post.audits.order(:version).pluck(:version)).to eq([1, 2, 3])
    end

    it "refreshes a single SQL preview after a competing commit before locking" do
      post = Post.create!(title: "A")
      PostAudit.cache do
        post.audit_sql
        competing_write { PostAudit.batch_insert([Post.find(post.id)], force: true) }.value
        post.with_lock { PostAudit.connection.execute(post.audit_sql) }
      end
      expect(post.audits.ascending.map(&:version)).to eq([1, 2, 3])
    end

    [:repeatable_read, :serializable].each do |isolation|
      it "propagates a #{isolation} conflict without replaying the capture or retaining history" do
        post = Post.create!(title: "A")
        calls = 0
        worker = Post.transaction do
          Post.find(post.id).update!(title: "B")
          wait_for_lock do
            Post.transaction(isolation: isolation) do
              PostAudit.batch_insert do
                calls += 1
                post.update!(title: "C")
              end
            end
          rescue ActiveRecord::SerializationFailure
            :conflict
          end
        end
        expect(worker.value).to eq(:conflict)
        expect(calls).to eq(1)
        expect(post.reload.title).to eq("B")
        expect(post.audits.ascending.map(&:version)).to eq([1, 2])
        expect(post.revisions.pluck(:title)).to eq(["A"])
        post.update!(title: "D")
        expect(post.audits.ascending.last.audited_changes).to eq("title" => %w[B D])
        expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B])
      end
    end

    [:ordinary, :capture, :revision_only, :audit_only].each do |mode|
      it "takes the committed preimage after a lock wait in #{mode} mode" do
        post = Post.create!(title: "A", body: "old")
        worker = Post.transaction do
          Post.find(post.id).update!(title: "B", body: "new")
          wait_for_lock do
            edit = -> { post.update!(title: "C") }
            case mode
            when :ordinary then edit.call
            when :capture then PostAudit.batch_insert { edit.call }
            when :revision_only then Post.without_auditing { edit.call }
            when :audit_only then Post.without_revisions { edit.call }
            end
          end
        end
        worker.value
        expect(post.reload.attributes.values_at("title", "body")).to eq(%w[C new])
        aggregate_failures do
          unless mode == :revision_only
            expect(post.audits.ascending.drop(1).map(&:audited_changes)).to eq([
              {"title" => %w[A B], "body" => %w[old new]}, {"title" => %w[B C]}
            ])
          end
          unless mode == :audit_only
            expect(post.revisions.order(:version).pluck(:title, :body)).to eq([%w[A old], %w[B new]])
          end
        end
      end
    end

    it "allocates a revision outside a cached maximum after another connection commits" do
      post = Post.create!(title: "A")
      PostRevision.cache do
        expect(post.current_version).to eq(0)
        competing_write { Post.find(post.id).update!(title: "B") }.value
        Post.without_auditing { post.update!(title: "C") }
      end
      expect(post.revisions.order(:version).pluck(:version, :title)).to eq([[1, "A"], [2, "B"]])
    end

    it "keeps a peer's other fields in the snapshot without overwriting pending input" do
      post = Post.create!(title: "A", body: "old")
      post.title = "C"
      Post.find(post.id).update!(body: "new")
      post.save!
      expect(post.revisions.order(:version).last.body).to eq("new")
      expect(post.reload.attributes.values_at("title", "body")).to eq(%w[C new])
    end

    it "omits a repeated assignment that a peer already committed" do
      post = Post.create!(title: "A")
      Post.find(post.id).update!(title: "B")
      post.update!(title: "B")
      expect(post.audits.ascending.map(&:version)).to eq([1, 2])
    end

    it "redacts the committed value before a captured audit reaches storage" do
      post = Post.create!(title: "A", body: "one")
      Post.find(post.id).update!(title: "B", body: "two")
      Post.with_audited_options(redacted: [:body]) do
        PostAudit.batch_insert { post.update!(title: "C", body: "three") }
      end
      expect(post.audits.ascending.last.audited_changes).to eq(
        "title" => %w[B C], "body" => ["[REDACTED]", "[REDACTED]"]
      )
    end

    it "takes the current row on a stale destroy, including captured destroys" do
      post = Post.create!(title: "A")
      Post.find(post.id).update!(title: "B")
      PostAudit.batch_insert { post.destroy! }
      expect(post.audits.ascending.last.audited_changes["title"]).to eq("B")
    end

    it "retains omitted source columns in a complete snapshot after a partial select" do
      post = Post.create!(title: "A", body: "old", status: "draft")
      partial = Post.select(:id, :title, :body).find(post.id)
      Post.find(post.id).update!(status: "active")
      partial.update!(title: "B")
      expect(post.revisions.order(:version).last.status).to eq("active")
      expect(partial.has_attribute?(:status)).to be(false)
    end

    it "keeps rollback and a later write on the same instance separate" do
      post = Post.create!(title: "A")
      Post.transaction(requires_new: true) do
        post.update!(title: "discarded")
        raise ActiveRecord::Rollback
      end
      Post.find(post.id).update!(title: "peer")
      post.update!(title: "kept")
      expect(post.audits.ascending.last.audited_changes["title"]).to eq(%w[peer kept])
      expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A peer])
    end

    it "reads a single committed projection for both histories" do
      post = Post.create!(title: "A", body: "one")
      reads = 0
      listener = lambda do |*args|
        sql = args.last[:sql]
        reads += 1 if sql.start_with?("SELECT") && sql.include?('FROM "posts"')
      end
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { post.update!(title: "B") }
      expect(reads).to eq(1)
      expect(post.revisions.first.title).to eq("A")
      expect(post.audits.ascending.last.audited_changes["title"]).to eq(%w[A B])
    end

    it "serializes overlapping batches from the first audit through commit" do
      first = Post.without_auditing { Post.create!(title: "first") }
      second = Post.create!(title: "second")
      worker = PostAudit.transaction do
        PostAudit.batch_insert([first, second], force: true)
        wait_for_lock do
          PostAudit.batch_insert(force: true) { |batch| batch.concat([second, first, first]) }
        end
      end
      worker.value
      expect(first.audits.order(:version).pluck(:version)).to eq([1, 2, 3])
      expect(second.audits.order(:version).pluck(:version)).to eq([1, 2, 3])
    end

    it "lets the caller finish generated SQL before an ordinary update audits the same row" do
      post = Post.create!(title: "first")
      worker = post.with_lock do
        sql = PostAudit.batch_insert_sql([post], force: true)
        waiting = wait_for_lock { Post.find(post.id).update!(title: "next") }
        PostAudit.connection.execute(sql)
        waiting
      end
      worker.value
      expect(post.audits.order(:version).pluck(:version)).to eq([1, 2, 3])
      expect(post.audits.last.audited_changes["title"]).to eq(["first", "next"])
    end

    it "allows an unrelated writer and reuses a rolled-back version after waiting" do
      post = Post.create!(title: "A")
      other = Post.create!(title: "other")
      worker = nil
      PostAudit.transaction do
        PostAudit.batch_insert([post], force: true)
        worker = wait_for_lock { PostAudit.batch_insert([post], force: true, context: {kept: true}) }
        Timeout.timeout(5) { competing_write { PostAudit.batch_insert([other], force: true) }.value }
        raise ActiveRecord::Rollback
      end
      worker.value
      expect(post.audits.ascending.map(&:version)).to eq([1, 2])
      expect(post.audits.last.audited_context).to eq("kept" => true)
      expect(other.audits.ascending.map(&:version)).to eq([1, 2])
    end

    it "detects a collision when callers execute detached previews without locking" do
      post = Post.create!(title: "A")
      sql = PostAudit.batch_insert_sql([post], force: true)
      competing_write { |connection| connection.execute(PostAudit.batch_insert_sql([post], force: true)) }.value
      expect { PostAudit.transaction { PostAudit.connection.execute(sql) } }.to raise_error(ActiveRecord::RecordNotUnique)
      expect(post.audits.ascending.map(&:version)).to eq([1, 2])
    end

    it "waits on the lower key before locking a later key from reversed input" do
      first, second = %w[A B].map { |title| Post.create!(title: title) }
      worker = nil
      begin
        first.with_lock do
          worker = wait_for_lock { PostAudit.batch_insert([second, first], force: true) }
          second.lock!("FOR NO KEY UPDATE NOWAIT")
        end
      ensure
        worker&.value
      end
      expect([first, second].map { |post| post.audits.ascending.map(&:version) }).to eq([[1, 2], [1, 2]])
    end

    it "commits three overlapping writers in one serial order for both keys" do
      first, second = %w[A B].map { |title| Post.create!(title: title) }
      workers = []
      waiters = []
      PostAudit.transaction do
        PostAudit.batch_insert([first, second], force: true, context: {writer: "leader"})
        [[second, first], [first, second]].each_with_index do |order, index|
          workers << wait_for_lock(waiters: waiters) do
            PostAudit.batch_insert(order, force: true, context: {writer: index})
          end
        end
      end
      workers.each(&:value)
      histories = [first, second].map do |post|
        rows = post.audits.ascending.drop(1)
        expect(rows.map(&:version)).to eq([2, 3, 4])
        rows.map { |row| row.audited_context.fetch("writer") }
      end
      expect(histories.first).to eq(histories.last)
      expect(histories.first).to start_with("leader")
      expect(histories.first.drop(1)).to contain_exactly(0, 1)
    end

    it "refuses a stale persisted source that disappeared before locking" do
      post = Post.create!(title: "first")
      Post.find(post.id).destroy!
      expect { PostAudit.batch_insert([post], force: true) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(post.audits.order(:version).pluck(:action)).to eq(%w[create destroy])
    end
  end
end
