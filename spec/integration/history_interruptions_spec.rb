require "spec_helper"
require "support/competing_writers"

RSpec.describe "PostgreSQL history interruptions", type: :integration do
  include CompetingWriters

  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter?
    cleanup_test_data
    reset_active_version_context
  end

  def interrupt_insert(table, fault, &write)
    blocked = []
    worker = nil
    Post.transaction do
      connection = Post.connection
      connection.execute("LOCK TABLE #{connection.quote_table_name(table)} IN SHARE MODE")
      worker = wait_for_lock(waiters: blocked) do
        Post.transaction do
          Post.connection.execute("SET LOCAL statement_timeout = '4s'")
          Post.connection.execute("SET LOCAL #{fault} = '350ms'") unless fault == :cancel
          write.call
          :committed
        end
      rescue ActiveRecord::StatementInvalid => error
        error
      end
      if fault == :cancel
        # Cancel only this test's confirmed waiter, while holding the blocking lock.
        expect(connection.select_value("SELECT pg_cancel_backend(#{blocked.fetch(0)})")).to be(true)
      end
      Timeout.timeout(6) { worker.value }
    end
  ensure
    worker&.join(5)
  end

  [PostAudit, PostRevision].each do |destination|
    {cancel: :exception, lock_timeout: :silent, statement_timeout: :log}.each do |fault, behavior|
      it "aborts the save on #{destination} #{fault} with #{behavior} handling" do
        post = Post.create!(title: "A", body: "same")
        config = ActiveVersion.config
        option = (destination == PostAudit) ? :audit_error_behavior : :revision_error_behavior
        original = config.public_send(option)
        config.public_send("#{option}=", behavior)
        allow(ActiveVersion).to receive(:logger).and_return(Logger.new(File::NULL)) if behavior == :log
        error = interrupt_insert(destination.table_name, fault) { post.update!(title: "B") }
        expected = (fault == :lock_timeout) ? ActiveRecord::LockWaitTimeout : ActiveRecord::QueryAborted
        aggregate_failures do
          expect(error).to be_a(expected)
          expect(post.reload.title).to eq("A")
          expect(post.audits.ascending.map(&:version)).to eq([1])
          expect(post.revisions.count).to eq(0)
        end
        post.update!(title: "C")
        expect(post.audits.ascending.last.audited_changes).to eq("title" => %w[A C])
        expect(post.revisions.pluck(:version, :title)).to eq([[1, "A"]])
      ensure
        config&.public_send("#{option}=", original)
      end
    end
  end

  it "discards a cancelled batch without replaying it or leaking capture state" do
    post = Post.create!(title: "A", body: "same")
    calls = 0
    error = interrupt_insert(PostAudit.table_name, :cancel) do
      PostAudit.batch_insert do
        calls += 1
        post.update!(title: "B")
      end
    end
    expect(error).to be_a(ActiveRecord::QueryAborted)
    expect(calls).to eq(1)
    expect(post.reload.title).to eq("A")
    expect(post.revisions.count).to eq(0)
    expect(post.audits.ascending.map(&:version)).to eq([1])
  end
end
