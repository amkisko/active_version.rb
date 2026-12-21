require "spec_helper"
require "support/competing_writers"

RSpec.describe "History source identities", type: :integration do
  include CompetingWriters

  before(:all) do
    DatabaseHelper.setup
    connection = Post.connection
    connection.create_table :keyed_posts do |table|
      table.string :code, null: false, index: {unique: true}
      table.string :title
      table.timestamps
    end
    connection.create_table :keyed_post_audits do |table|
      table.string :auditable_type
      table.string :auditable_id
      table.integer :version
      table.string :action
      table.text :audited_changes
      table.timestamps
      table.index [:auditable_type, :auditable_id, :version], unique: true
    end
    connection.create_table :keyed_post_revisions do |table|
      table.string :source_code
      table.integer :version
      table.string :title
      table.timestamps
      table.index [:source_code, :version], unique: true
    end
  end

  after(:all) do
    [:keyed_post_revisions, :keyed_post_audits, :keyed_posts].each do |table|
      Post.connection.drop_table(table, if_exists: true)
    end
    DatabaseHelper.teardown
  end

  before do
    cleanup_test_data
    reset_active_version_context
    stub_const("KeyedPost", Class.new(ApplicationRecord))
    stub_const("KeyedPostAudit", Class.new(ApplicationRecord))
    stub_const("KeyedPostRevision", Class.new(ApplicationRecord))
    KeyedPostRevision.include(ActiveVersion::Revisions::RevisionRecord)
    KeyedPostRevision.configure_revision(foreign_key: :source_code, identity_resolver: "code")
    KeyedPostAudit.include(ActiveVersion::Audits::AuditRecord)
    KeyedPost.include(ActiveVersion::Revisions::HasRevisions)
    KeyedPost.include(ActiveVersion::Audits::HasAudits)
    KeyedPost.has_revisions(as: KeyedPostRevision)
    KeyedPost.has_audits(as: KeyedPostAudit, identity_resolver: :code)
    [KeyedPostAudit, KeyedPostRevision, KeyedPost].each(&:delete_all)
  end

  def committed
    [KeyedPost.order(:id).pluck(:id, :code, :title), KeyedPostAudit.order(:id).pluck(:auditable_id, :version),
      KeyedPostRevision.order(:id).pluck(:source_code, :version, :title)]
  end

  it "resolves the owner when the destination loads before the identity option" do
    post = KeyedPost.create!(code: "owner", title: "initial")
    expect(KeyedPostAudit.first.auditable).to eq(post)
  end

  def stale_editor
    post = KeyedPost.create!(code: "old", title: "owner")
    post.update!(title: "updated")
    KeyedPost.where(id: post.id).update_all(code: "new")
    post
  end

  [:update, :destroy, :audit_batch, :revision_batch, :snapshot, :switch, :revert].each do |operation|
    it "rejects a stale source during #{operation}" do
      post = stale_editor
      before = committed
      expect {
        case operation
        when :update then post.update!(title: "stale")
        when :destroy then KeyedPost.without_auditing { post.destroy! }
        when :audit_batch then KeyedPostAudit.batch_insert([post], force: true)
        when :revision_batch then KeyedPostRevision.batch_insert([post], force: true, upsert: true)
        when :snapshot then post.create_snapshot!
        when :switch then post.switch_to!(1)
        when :revert then post.revert_to(version: 1)
        end
      }.to raise_error(ActiveRecord::StaleObjectError)
      expect(committed).to eq(before)
    end
  end

  [:audit_batch, :revision_batch, :snapshot, :destroy].each do |operation|
    it "does not use a peer's pending primary key for #{operation}" do
      first, second = %w[first second].map { |title| Post.create!(title: title) }
      first.id = second.id
      expect {
        case operation
        when :audit_batch then PostAudit.batch_insert([first], force: true)
        when :revision_batch then PostRevision.batch_insert([first], force: true)
        when :snapshot then first.create_snapshot!
        when :destroy then first.destroy!
        end
      }.to raise_error(ActiveRecord::StaleObjectError)
      expect(second.audits.ascending.map(&:version)).to eq([1])
      expect(second.revisions.count).to eq(0)
    end
  end

  it "checks every input copy when a batch repeats a primary key" do
    post = stale_editor
    fresh = KeyedPost.find(post.id)
    before = committed
    expect { KeyedPostAudit.batch_insert([fresh, post], force: true) }.to raise_error(ActiveRecord::StaleObjectError)
    expect(committed).to eq(before)
  end

  it "checks named owners in bounded pages and retains repeated valid events" do
    KeyedPost.insert_all!(501.times.map { |index| {code: "source-#{index}", title: "before"} })
    posts = KeyedPost.order(:id).to_a
    reads = 0
    count_reads = lambda do |*args|
      reads += 1 if args.last[:sql].match?(/SELECT .* FROM "keyed_posts"/i)
    end
    ActiveSupport::Notifications.subscribed(count_reads, "sql.active_record") do
      KeyedPostAudit.batch_insert([*posts.reverse, posts.first], force: true)
      KeyedPostRevision.batch_insert(posts.reverse, force: true)
    end
    expect(reads).to eq(4)
    expect(posts.first.audits.order(:version).pluck(:version)).to eq([1, 2])
    expect(KeyedPostRevision.order(:source_code).pluck(:source_code)).to eq(posts.map(&:code).sort)
    expect(KeyedPostAudit.count).to eq(502)
  end

  [false, true].each do |merge|
    it "uses a single resolved identity for the snapshot with merge=#{merge}" do
      original = Post.revision_options
      post = Post.create!(title: "initial")
      peer = Post.create!(title: "peer")
      post.create_snapshot! if merge
      peer.create_snapshot!
      identities = [post.id, peer.id]
      Post.revision_options = original.merge(identity_resolver: -> { identities.shift || id })
      snapshot = post.create_snapshot!(debounce_time: merge ? 60 : nil)
      expect(snapshot).to have_attributes(post_id: post.id, version: 1)
      expect(post.revisions.pluck(:version)).to eq([1])
    ensure
      Post.revision_options = original
    end
  end

  it "uses the selected owner for the maximum in generated audit SQL" do
    post = Post.create!(title: "initial")
    peer = Post.create!(title: "peer")
    peer.update!(title: "new")
    identities = [post.id, peer.id]
    post.title = "saved"
    Post.with_audited_options(identity_resolver: -> { identities.shift || id }) do
      PostAudit.connection.execute(post.audit_sql)
    end
    expect(post.audits.ascending.map(&:version)).to eq([1, 2])
  end

  it "keeps the implicit version and owner together on a generated upsert" do
    original = Post.revision_options
    post = Post.create!(title: "initial")
    peer = Post.create!(title: "peer")
    peer.create_snapshot!
    identities = [post.id, peer.id]
    Post.revision_options = original.merge(identity_resolver: -> { identities.shift || id })
    PostRevision.connection.execute(post.revision_sql(upsert: true))
    expect(peer.revisions.pluck(:title)).to eq(["peer"])
    expect(post.revisions.pluck(:version, :title)).to eq([[1, "initial"]])
  ensure
    Post.revision_options = original
  end

  [:capture, :audit_batch, :revision_batch, :snapshot].product([:commit, :rollback]).each do |operation, outcome|
    it "checks the owner for #{operation} after waiting for a PostgreSQL #{outcome}" do
      skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter?
      post = KeyedPost.create!(code: "old", title: "first")
      worker = nil
      KeyedPost.transaction do
        KeyedPost.where(id: post.id).update_all(code: "new")
        worker = wait_for_lock do
          case operation
          when :capture then KeyedPostAudit.batch_insert { post.update!(title: "next") }
          when :audit_batch then KeyedPostAudit.batch_insert([post], force: true)
          when :revision_batch then KeyedPostRevision.batch_insert([post], force: true)
          when :snapshot then post.create_snapshot!
          end
          :written
        rescue ActiveRecord::StaleObjectError
          :stale
        end
        raise ActiveRecord::Rollback if outcome == :rollback
      end

      allowed = outcome == :rollback
      expect(worker.value).to eq(allowed ? :written : :stale)
      title = (allowed && operation == :capture) ? "next" : "first"
      audits = (allowed && [:capture, :audit_batch].include?(operation)) ? [["old", 1], ["old", 2]] : [["old", 1]]
      revisions = (allowed && operation != :audit_batch) ? [["old", 1, "first"]] : []
      expect(committed).to eq([[[post.id, allowed ? "old" : "new", title]], audits, revisions])
    end
  end
end
