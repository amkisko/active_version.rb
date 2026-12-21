require "spec_helper"
require "support/database"
require "support/models"

RSpec.describe "ActiveVersion Error Handling", type: :integration do
  before(:all) do
    DatabaseHelper.setup
  end

  after(:all) do
    DatabaseHelper.teardown
  end

  around do |example|
    config = ActiveVersion.config
    audit = config.audit_error_behavior
    revision = config.revision_error_behavior
    example.run
  ensure
    config.audit_error_behavior = audit
    config.revision_error_behavior = revision
  end

  before do
    Post.destroy_all
    PostAudit.destroy_all
    ActiveVersion.config.audit_error_behavior = :log
    ActiveVersion.config.revision_error_behavior = :exception
  end

  it "honors a disabled logger for ordinary audit and revision failures" do
    allow(ActiveVersion).to receive(:logger).and_return(nil)
    ActiveVersion.config.revision_error_behavior = :log
    post = Post.create!(title: "initial")
    allow(PostAudit).to receive(:create!).and_raise(StandardError, "audit failure")
    allow(post.revisions).to receive(:create!).and_raise(StandardError, "revision failure")
    expect(post.update!(title: "saved")).to be(true)
    expect(post.reload.title).to eq("saved")
  end

  it "keeps statement details out of audit warnings and failure notifications" do
    post = Post.create!(title: "A")
    log = StringIO.new
    allow(ActiveVersion).to receive(:logger).and_return(Logger.new(log))
    allow(PostAudit).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "row contains private-body")
    errors = []
    listener = ->(*args) { errors << args.last[:error] }
    ActiveSupport::Notifications.subscribed(listener, "audit_write_failed.active_version") { post.update!(title: "B") }
    expect(errors.pluck(:class)).to eq(["ActiveRecord::StatementInvalid"])
    expect([log.string, errors.first[:message]].join).not_to include("private-body")
  end

  [PostAudit, PostRevision].each do |destination|
    it "propagates a transaction rollback during #{destination} insertion even in silent mode" do
      post = Post.create!(title: "initial")
      ActiveVersion.config.audit_error_behavior = ActiveVersion.config.revision_error_behavior = :silent
      target = (destination == PostAudit) ? PostAudit : post.revisions
      allow(target).to receive(:create!).and_raise(ActiveRecord::SerializationFailure, "conflict")
      expect { post.update!(title: "aborted") }.to raise_error(ActiveRecord::SerializationFailure)
      expect(post.reload.title).to eq("initial")
      expect(post.audits.count).to eq(1)
      expect(post.revisions.count).to eq(0)
    end
  end

  describe "configurable error behavior" do
    it "logs errors by default" do
      allow(PostAudit).to receive(:create!).and_raise(StandardError.new("Database error"))
      logger = double("logger")
      allow(logger).to receive(:warn)
      allow(ActiveVersion).to receive(:logger).and_return(logger)

      post = Post.create!(title: "Test")
      post.title = "Updated"
      post.save!

      expect(logger).to have_received(:warn).at_least(:once).with(/Unable to create audit/)
    end

    it "raises exception when error_behavior is :exception" do
      ActiveVersion.config.audit_error_behavior = :exception
      post = Post.create!(title: "Test")
      allow(PostAudit).to receive(:create!).and_raise(StandardError.new("Database error"))
      expect {
        post.title = "Updated"
        post.save!
      }.to raise_error(StandardError, "Database error")
    end

    it "raises exception for create action when error_behavior is :exception" do
      ActiveVersion.config.audit_error_behavior = :exception
      allow(PostAudit).to receive(:create!).and_raise(StandardError.new("Create audit failed"))

      expect {
        Post.create!(title: "Test")
      }.to raise_error(StandardError, "Create audit failed")
    end

    it "silently ignores errors when error_behavior is :silent" do
      ActiveVersion.config.audit_error_behavior = :silent
      allow(PostAudit).to receive(:create!).and_raise(StandardError.new("Database error"))
      logger = double("logger")
      allow(logger).to receive(:warn)
      allow(ActiveVersion).to receive(:logger).and_return(logger)

      post = Post.create!(title: "Test")
      post.title = "Updated"
      post.save!

      expect(logger).not_to have_received(:warn)
    end

    it "allows per-model error behavior" do
      custom_post_class = Class.new(ApplicationRecord) do
        self.table_name = "posts"
        def self.name
          "CustomPost"
        end

        include ActiveVersion::Audits::HasAudits

        has_audits error_behavior: :exception
      end

      post = custom_post_class.create!(title: "Test")
      allow(PostAudit).to receive(:create!).and_raise(StandardError.new("Database error"))
      expect {
        post.title = "Updated"
        post.save!
      }.to raise_error(StandardError)
    end
  end

  describe "revision error behavior" do
    let(:post) { Post.create!(title: "Test", body: "Body") }

    it "raises when revision_error_behavior is :exception" do
      ActiveVersion.config.revision_error_behavior = :exception
      allow(post.revisions).to receive(:create!).and_raise(StandardError.new("Database error"))

      expect { post.create_snapshot! }.to raise_error(/Failed to create revision/)
    end

    it "logs when revision_error_behavior is :log" do
      ActiveVersion.config.revision_error_behavior = :log
      allow(post.revisions).to receive(:create!).and_raise(StandardError.new("Database error"))
      logger = double("logger")
      allow(logger).to receive(:warn)
      allow(ActiveVersion).to receive(:logger).and_return(logger)

      expect(post.create_snapshot!).to be_nil
      expect(logger).to have_received(:warn).with(/Failed to create revision/)
    end

    it "silently ignores revision errors when revision_error_behavior is :silent" do
      ActiveVersion.config.revision_error_behavior = :silent
      allow(post.revisions).to receive(:create!).and_raise(StandardError.new("Database error"))
      logger = double("logger")
      allow(logger).to receive(:warn)
      allow(ActiveVersion).to receive(:logger).and_return(logger)

      expect(post.create_snapshot!).to be_nil
      expect(logger).not_to have_received(:warn)
    end
  end
end
