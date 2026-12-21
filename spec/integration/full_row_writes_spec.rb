require "spec_helper"

RSpec.describe "Full-row updates", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  around do |example|
    previous = Post.partial_updates
    Post.partial_updates = false
    example.run
  ensure
    Post.partial_updates = previous
  end

  it "records a peer's overwritten field even when only the title is dirty" do
    post = Post.create!(title: "A", body: "old")
    Post.find(post.id).update!(body: "peer")
    post.update!(title: "B")
    expect(post.reload.body).to eq("old")
    expect(post.audits.ascending.last.audited_changes).to eq("body" => %w[peer old], "title" => %w[A B])
    expect(post.revisions.order(:version).pluck(:title, :body)).to eq([%w[A old], %w[A peer]])
  end

  it "records a full save without local changes or a timestamp update" do
    post = Post.create!(title: "A")
    Post.find(post.id).update!(title: "B")
    PostAudit.batch_insert { post.save!(touch: false) }
    expect(post.reload.title).to eq("A")
    expect(post.audits.ascending.drop(1).map(&:audited_changes)).to eq([{"title" => %w[A B]}, {"title" => %w[B A]}])
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B])
  end

  it "keeps revision-only overwrites recoverable and skips a subsequent identical save" do
    post = Post.create!(title: "A")
    Post.find(post.id).update!(title: "B")
    Post.without_auditing { 2.times { post.save!(touch: false) } }
    expect(post.reload.title).to eq("A")
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B])
  end

  it "records only the selected fields that Rails writes" do
    post = Post.create!(title: "A", body: "old")
    copy = Post.select(:id, :title).find(post.id)
    post.update!(title: "B", body: "peer")
    copy.save!(touch: false)
    expect(post.reload.attributes.values_at("title", "body")).to eq(%w[A peer])
    expect(post.audits.ascending.last.audited_changes).to eq("title" => %w[B A])
    expect(post.revisions.order(:version).last.body).to eq("peer")
  end

  it "takes a complete snapshot when a revision condition accepts the write" do
    calls = 0
    Post.has_revisions(as: PostRevision, if: ->(record) {
      calls += 1
      record.title == "C"
    })
    post = Post.create!(title: "A", body: "old")
    Post.find(post.id).update!(body: "peer")
    Post.with_audited_options(only: :title) { post.update!(title: "C") }
    expect(calls).to eq(2)
    expect(post.audits.ascending.last.audited_changes).to eq("title" => %w[A C])
    expect(post.revisions.pluck(:title, :body)).to eq([%w[A peer]])
  ensure
    Post.has_revisions(as: PostRevision)
  end

  it "keeps redo after a timestamp-only full save" do
    post = Post.create!(title: "A", body: "old")
    post.update!(title: "B")
    post.undo!
    post.save!
    expect(post.redo!).to be(true)
    expect(post.reload.title).to eq("B")
  end

  it "applies exclusions and redaction to implicitly overwritten values" do
    post = Post.create!(title: "A", body: "old", status: "draft")
    Post.find(post.id).update!(body: "peer", status: "active")
    Post.with_audited_options(redacted: [:body], except: [:status]) do
      Post.without_revisions { post.update!(title: "B") }
    end
    expect(post.audits.ascending.last.audited_changes).to eq(
      "title" => %w[A B], "body" => ["[REDACTED]", "[REDACTED]"]
    )
  end
end
