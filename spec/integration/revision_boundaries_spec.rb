require "spec_helper"
require "timeout"

RSpec.describe "Revision boundaries", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  def editor
    post = Post.create!(title: "A")
    %w[B C].each { |title| post.update!(title: title) }
    post.undo!
    post
  end

  def stored_state(post)
    [Post.find(post.id).title, post.revisions.order(:version).pluck(:id, :version, :title), post.audits.order(:version).pluck(:id)]
  end

  [:extension, :replacement].each do |change|
    it "rejects a branch edit after a peer history #{change} and reload" do
      post = editor
      peer = Post.find(post.id)
      2.times { peer.undo! } if change == :replacement
      peer.update!(title: "D")
      peer.update!(title: "B") if change == :replacement
      post.reload
      original = stored_state(post)
      expect { post.update!(title: "E") }.to raise_error(ActiveRecord::StaleObjectError)
      expect(stored_state(post)).to eq(original)
      expect(post.current_version).to eq(2)
      expect(Post.find(post.id).update!(title: "E")).to be(true)
    end
  end

  [:undo!, :redo!].each do |step|
    it "does not adopt a peer extension during another #{step}" do
      post = editor
      Post.find(post.id).update!(title: "D")
      expect(post.reload.public_send(step)).to be(true)
      original = stored_state(post)
      expect { post.update!(title: "E") }.to raise_error(ActiveRecord::StaleObjectError)
      expect(stored_state(post)).to eq(original)
    end
  end

  it "refuses to redo a replaced slot before writing the source" do
    post = editor
    last = post.revisions.find_by!(version: 3)
    last.delete
    PostRevision.insert!(last.attributes.except("id").merge("title" => "replacement"))
    original = stored_state(post)
    expect { post.redo! }.to raise_error(ActiveRecord::StaleObjectError)
    expect(stored_state(post)).to eq(original)
  end

  it "reads at most one snapshot per move after opening the branch" do
    post = Post.create!(title: "live", body: "same")
    PostRevision.insert_all!((1..20).map { |version| {post_id: post.id, version: version, title: version.to_s, body: "same"} })
    expect(post.undo!).to be(true)
    reads = 0
    listener = lambda do |*args|
      sql = args.last[:sql]
      reads += 1 if sql.start_with?("SELECT") && sql.include?("post_revisions")
    end
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
      19.times { expect(post.undo!).to be(true) }
      20.times { expect(post.redo!).to be(true) }
    end
    expect(post.reload.title).to eq("live")
    expect(reads).to be <= 39
  end

  it "keeps interleaved histories intact across a deep branch rollback and edit" do
    post = Post.create!(title: "live")
    peer = Post.create!(title: "peer")
    versions = (1..1001).step(2).to_a
    PostRevision.insert_all!(versions.flat_map do |version|
      [post, peer].map { |record| {post_id: record.id, version: version, title: version.to_s} }
    end)
    expect(post.switch_to!(1)).to be(true)
    Post.transaction(requires_new: true) do
      post.update!(title: "discarded")
      expect(post.revisions.pluck(:version)).to eq([1])
      raise ActiveRecord::Rollback
    end
    expect(post.reload.redo!).to be(true)
    expect(post.title).to eq("3")
    post.update!(title: "next")
    expect(post.revisions.order(:version).pluck(:version)).to eq([1, 3])
    expect(peer.revisions.order(:version).pluck(:version)).to eq(versions)
  end

  it "rolls redo back if a subscriber fails and the outer transaction continues" do
    post = editor
    original = stored_state(post)
    listener = ->(*) { raise "listener failed" }
    Post.transaction do
      ActiveSupport::Notifications.subscribed(listener, "revision_switch_applied.active_version") do
        expect { post.redo! }.to raise_error(RuntimeError, "listener failed")
      end
    end
    expect(stored_state(post)).to eq(original)
    expect(post.reload.current_version).to eq(2)
    expect(post.redo!).to be(true)
  end

  it "allows an edit when a peer change rolled back" do
    post = editor
    Post.transaction(requires_new: true) do
      Post.find(post.id).update!(title: "D")
      raise ActiveRecord::Rollback
    end
    post.reload.update!(title: "E")
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B])
  end

  it "starts a duplicate with its own empty history" do
    copy = editor.dup
    copy.save!
    expect(copy.current_version).to eq(0)
    copy.update!(title: "copy")
    expect(copy.revisions.pluck(:version, :title)).to eq([[1, "B"]])
  end

  it "does not leave an audit if the caller rescues a conflict inside a transaction" do
    post = editor
    Post.find(post.id).update!(title: "D")
    original = stored_state(post)
    Post.transaction do
      expect { post.reload.update!(title: "E") }.to raise_error(ActiveRecord::StaleObjectError)
    end
    expect(stored_state(post)).to eq(original)
  end

  it "preserves an unversioned peer edit before replacing a redo branch" do
    post = editor
    Post.without_revisions { Post.find(post.id).update!(title: "peer") }
    post.update!(title: "D")
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B peer])
    expect(post.undo!).to be(true)
    expect(post.reload.title).to eq("peer")
  end

  it "checks the branch after waiting for a peer even without audit callbacks" do
    skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter?
    post = editor
    ready = Queue.new
    worker = nil
    Post.transaction do
      Post.find(post.id).update!(title: "D")
      worker = Thread.new do
        Post.connection_pool.with_connection do |connection|
          ready << connection.raw_connection.backend_pid
          Post.without_auditing { post.update!(title: "E") }
        rescue ActiveRecord::StaleObjectError
          :conflict
        end
      end
      Timeout.timeout(5) do
        pid = ready.pop
        until Post.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{pid}))")
          worker.value unless worker.alive?
          sleep 0.01
        end
      end
    end
    expect(worker.value).to eq(:conflict)
    expect(post.reload.title).to eq("D")
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B C B])
  ensure
    worker&.join(5)
  end

  it "rejects a replaced middle row even when both ends are unchanged" do
    post = editor
    post.undo!
    middle = post.revisions.find_by!(version: 2)
    middle.delete
    PostRevision.insert!(middle.attributes.except("id").merge("title" => "replacement"))
    original = stored_state(post)
    expect { post.update!(title: "E") }.to raise_error(ActiveRecord::StaleObjectError)
    expect(stored_state(post)).to eq(original)
  end

  it "allocates an implicit SQL version above the redo branch even for upserts" do
    post = editor
    PostRevision.connection.execute(post.revision_sql(upsert: true))
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B C B])
  end

  it "loads one complete snapshot to compare a deep history" do
    post = Post.create!(title: "A")
    12.times { |index| post.update!(title: index.to_s) }
    loaded = 0
    listener = lambda do |*args|
      event = args.last
      loaded += event[:record_count] if event[:class_name] == "PostRevision"
    end
    ActiveSupport::Notifications.subscribed(listener, "instantiation.active_record") do
      expect(post.diff_from(version: 10)["changes"]).to eq("title" => {"old" => "8", "new" => "11"})
    end
    expect(loaded).to eq(1)
  end

  it "rolls back history when a later callback aborts an edit in a transaction" do
    post = editor
    post.singleton_class.before_update { throw :abort if title == "E" }
    original = stored_state(post)
    Post.transaction { expect(post.update(title: "E")).to be(false) }
    expect(stored_state(post)).to eq(original)
    expect(post.reload.redo!).to be(true)
    expect(post.title).to eq("C")
  end

  it "discards both histories if an ordinary update aborts in an outer transaction" do
    post = Post.create!(title: "A")
    post.singleton_class.before_update { throw :abort }
    original = stored_state(post)
    Post.transaction { expect(post.update(title: "B")).to be(false) }
    expect(stored_state(post)).to eq(original)
  end

  it "preserves both histories when destroy aborts in an outer transaction" do
    post = editor
    post.singleton_class.before_destroy { throw :abort }
    original = stored_state(post)
    Post.transaction { expect(post.destroy).to be(false) }
    expect(stored_state(post)).to eq(original)
  end
end
