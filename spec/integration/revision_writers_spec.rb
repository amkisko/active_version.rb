require "spec_helper"

RSpec.describe "Revision writers", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  def restricted_source
    Class.new(ApplicationRecord) do
      self.table_name = "posts"
      def self.name = "RestrictedPost"
      include ActiveVersion::Revisions::HasRevisions

      has_revisions as: PostRevision, only: [:title, :body], except: :body
    end
  end

  [:callback, :manual, :single, :explicit, :captured].each do |path|
    it "limits persisted snapshot fields for #{path}" do
      post = restricted_source.create!(title: "A", body: "private", status: "hidden")
      case path
      when :callback then post.update!(title: "B")
      when :manual then post.create_snapshot!(only: [:title, :body, :status])
      when :single then PostRevision.connection.execute(post.revision_sql)
      when :explicit then PostRevision.batch_insert([post], force: true)
      when :captured then PostRevision.batch_insert { post.update!(title: "B") }
      end
      expect(post.revisions.pluck(:title, :body, :status)).to eq([["A", nil, nil]])
    end
  end

  it "restores only configured fields, including after a change of policy" do
    post = Post.create!(title: "A", body: "old")
    post.update!(title: "B", body: "live")
    source = restricted_source.find(post.id)
    source.undo!(append: true)
    expect(source.reload.body).to eq("live")
    expect(source.revisions.order(:version).pluck(:body)).to eq(["old", nil, nil])
    source.update!(title: "C")
    source.revert_to(version: 1)
    expect(source.reload.body).to eq("live")
  end

  it "persists both explicit and captured records in a collector block" do
    first = Post.create!(title: "A")
    second = Post.create!(title: "B")
    PostRevision.batch_insert(force: true) do |batch|
      first.update!(title: "new")
      batch << second
    end
    expect(PostRevision.order(:post_id).pluck(:post_id, :title)).to eq([[first.id, "A"], [second.id, "B"]])
  end

  it "keeps excluded columns on a mixed-policy upsert" do
    first = Post.create!(title: "a", body: "old")
    second = Post.create!(title: "b", body: "old")
    PostRevision.batch_insert([first, second], force: true)
    restricted = restricted_source.find(first.id)
    restricted.assign_attributes(title: "A", body: "private")
    second.assign_attributes(title: "B", body: "new")
    PostRevision.batch_insert([restricted, second], upsert: true)
    expect(PostRevision.order(:post_id).pluck(:title, :body)).to eq([["A", "old"], ["B", "new"]])
  end

  it "executes every separate statement with quoted data" do
    posts = ["x;y", "z';q"].map { |title| Post.create!(title: title) }
    PostRevision.batch_insert(posts, force: true, combine: false)
    expect(PostRevision.order(:post_id).pluck(:title)).to eq(posts.map(&:title))
  end

  it "discards rolled back captures and reuses their version number" do
    post = Post.create!(title: "A")
    PostRevision.batch_insert do
      post.update!(title: "B")
      Post.transaction(requires_new: true) do
        post.update!(title: "C")
        raise ActiveRecord::Rollback
      end
      post.reload.update!(title: "D")
    end
    expect(post.revisions.order(:version).pluck(:version, :title)).to eq([[1, "A"], [2, "B"]])
  end

  it "rolls back the source and audit when a revision batch fails" do
    post = Post.create!(title: "A")
    expect do
      PostRevision.batch_insert do
        post.update!(title: "B")
        raise "abort"
      end
    end.to raise_error("abort")
    expect(post.reload.title).to eq("A")
    expect(post.audits.count).to eq(1)
  end

  it "applies call exclusions even when a snapshot also specifies only" do
    post = Post.create!(title: "A", body: "private")
    post.create_snapshot!(only: [:title, :body], except: :body)
    post.title = "B"
    post.create_snapshot!(only: [:title, :body], except: :body, debounce_time: 60)
    expect(post.revisions.pluck(:title, :body)).to eq([["B", nil]])
  end

  it "does not restore historical excluded fields into a projected source" do
    post = Post.create!(title: "A", body: "old")
    post.update!(title: "B", body: "live")
    source = restricted_source.find(post.id)
    expect(source.at_version(1).body).to eq("live")
    expect(source.diff_from(version: 1)["changes"].keys).to eq(["title"])
  end

  it "keeps nested captures in source order" do
    post = Post.create!(title: "A")
    PostRevision.batch_insert do
      post.update!(title: "B")
      PostRevision.batch_insert { post.update!(title: "C") }
      post.update!(title: "D")
    end
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B C])
  end

  it "rejects a mixed destination before inserting either row" do
    other = Class.new(PostRevision)
    stub_const("OtherRevision", other)
    record = Class.new(ApplicationRecord) do
      self.table_name = "posts"
      def self.name = "Other"
      include ActiveVersion::Revisions::HasRevisions

      has_revisions as: OtherRevision
    end
    posts = [Post.create!(title: "A"), record.create!(title: "B")]
    expect { PostRevision.batch_insert(posts, force: true) }.to raise_error(ActiveVersion::ConfigurationError)
    expect(PostRevision.count).to eq(0)
  end

  it "keeps the caller's timestamp untouched when generating SQL" do
    time = Time.new(2026, 12, 19, 10, 0, 0, "+02:00").freeze
    post = Post.create!(title: "A")
    PostRevision.connection.execute(post.revision_sql(timestamp: time))
    expect(post.revisions.first.created_at).to eq(time)
  end

  it "uses the source's identity override without imposing an argument" do
    post = Post.create!(title: "A")
    def post.active_version_revision_identity_values = id
    PostRevision.batch_insert([post], force: true)
    expect(post.revisions.pluck(:title)).to eq(["A"])
  end

  it "rejects navigation over unflushed captures without changing the branch" do
    post = Post.create!(title: "A")
    post.update!(title: "B")
    expect do
      PostRevision.batch_insert do
        post.update!(title: "C")
        post.undo!
      end
    end.to raise_error(ActiveVersion::ConfigurationError)
    expect(post.reload.title).to eq("B")
    expect(post.revisions.pluck(:title)).to eq(["A"])
  end
end
