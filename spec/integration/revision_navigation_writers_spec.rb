require "spec_helper"
require "timeout"

RSpec.describe "Competing revision navigation", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter?
    cleanup_test_data
    reset_active_version_context
  end

  def editor
    post = Post.create!(title: "A")
    %w[B C].each { |title| post.update!(title: title) }
    post.undo!
    post
  end

  def replace_branch(post)
    peer = Post.find(post.id)
    2.times { peer.undo! }
    peer.undo! if post.current_version == 3
    peer.update!(title: "D")
    peer.update!(title: "E")
  end

  def compete(post, rollback: false, writer: method(:replace_branch))
    ready = Queue.new
    worker = nil
    Post.transaction do
      Post.lock.find(post.id)
      worker = Thread.new do
        Post.connection_pool.with_connection do |connection|
          ready << connection.raw_connection.backend_pid
          yield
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
      writer.call(post)
      raise ActiveRecord::Rollback if rollback
    end
    worker.value
  ensure
    worker&.join(5)
  end

  it "does not save a stale live value as the first redo snapshot after a wait" do
    post = Post.create!(title: "A", body: "old")
    post.update!(title: "B")
    writer = ->(source) { Post.find(source.id).update!(title: "C", body: "new") }
    expect(compete(post, writer: writer) { post.undo! }).to eq(:conflict)
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B])
    expect(post.reload.title).to eq("C")
    expect(post.undo!).to be(true)
    expect(post.redo!).to be(true)
    expect(post.reload.attributes.values_at("title", "body")).to eq(%w[C new])
  end

  it "rejects a replaced redo target after waiting for the writer" do
    post = editor
    expect(compete(post) { post.redo! }).to eq(:conflict)
    expect(post.current_version).to eq(2)
    expect(post.reload.title).to eq("E")
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B D])
    expect(post.audits.order(:version).last.audited_changes["title"]).to eq(%w[D E])
  end

  it "can redo after a competing writer rolls back" do
    post = editor
    expect(compete(post, rollback: true) { post.redo! }).to be(true)
    expect(post.reload.title).to eq("C")
  end

  it "reads the committed predecessor after waiting to undo" do
    post = editor
    post.switch_to!(3)
    expect(compete(post) { post.undo! }).to be(true)
    expect(post.reload.title).to eq("D")
  end

  it "switches to the committed snapshot after waiting without audit callbacks" do
    post = editor
    expect(compete(post) { Post.without_auditing { post.switch_to!(3) } }).to be(true)
    expect(post.reload.title).to eq("D")
    post.update!(title: "next")
    expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B D])
  end

  it "checks the redo target outside a previously populated query cache" do
    post = editor
    PostRevision.cache do
      expect(PostRevision.where(post_id: post.id).find_by(version: 3).title).to eq("C")
      Thread.new { Post.connection_pool.with_connection { replace_branch(post) } }.value
      expect { post.redo! }.to raise_error(ActiveRecord::StaleObjectError)
    end
    expect(post.reload.title).to eq("E")
  end
end
