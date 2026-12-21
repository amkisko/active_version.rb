require "spec_helper"

RSpec.describe "Audit payload writers", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
    stub_const("EventPost", Class.new(ApplicationRecord))
    stub_const("EventPostAudit", Class.new(ApplicationRecord))
    EventPost.table_name = "posts"
    EventPostAudit.table_name = "post_audits"
    EventPostAudit.include(ActiveVersion::Audits::AuditRecord)
    EventPost.include(ActiveVersion::Audits::HasAudits)
  end

  def configure_payloads
    provider = Class.new do
      def dump(value) = "event:#{JSON.generate(value)}"

      def load(value)
        JSON.parse(value.delete_prefix("event:")) if value&.start_with?("event:")
      end
    end
    EventPostAudit.register_storage_provider(:prefixed, provider.new)
    EventPostAudit.configure_audit(storage: :prefixed)
    EventPost.has_audits(as: EventPostAudit)
  end

  [:callback, :captured, :single, :combined, :separate].each do |path|
    it "round trips both configured payloads via #{path}" do
      configure_payloads
      post = EventPost.new(id: 431, title: "O'Brien")
      post.audit_context = {state: [false, nil]}
      case path
      when :callback then post.save!
      when :captured then EventPostAudit.batch_insert { post.save! }
      when :single then EventPostAudit.connection.execute(post.audit_sql)
      else EventPostAudit.batch_insert([post], combine: path == :combined)
      end
      row = EventPostAudit.last
      expect(row.audited_changes).to include("title" => "O'Brien")
      expect(row.audited_context[:state]).to eq([false, nil])
    end
  end

  it "captures changes and nested context before later edits in the block" do
    configure_payloads
    post = EventPost.create!(title: "old")
    labels = ["initial"]
    EventPostAudit.batch_insert(context: {labels: labels}) do
      post.update!(title: "saved")
      labels << "later"
      post.title << " pending"
    end
    row = EventPostAudit.last
    expect(row.audited_context[:labels]).to eq(["initial"])
    expect(row.audited_changes["title"]).to eq(%w[old saved])
  end

  [:callback, :captured, :single, :combined].each do |path|
    it "applies the provider to renamed columns via #{path}" do
      connection = Post.connection
      connection.create_table :event_post_audits do |table|
        table.references :auditable, polymorphic: true
        table.integer :version
        table.string :action
        table.text :delta
        table.text :metadata
        table.timestamps
      end
      EventPostAudit.table_name = "event_post_audits"
      EventPostAudit.configure_audit(changes_column: :delta, context_column: :metadata)
      configure_payloads
      post = EventPost.new(id: 382, title: "initial")
      post.audit_context = {ids: [1, 2]}
      case path
      when :callback then post.save!
      when :captured then EventPostAudit.batch_insert { post.save! }
      when :single then connection.execute(post.audit_sql)
      when :combined then EventPostAudit.batch_insert([post])
      end
      row = EventPostAudit.last
      expect(row.audited_changes).to include("title" => "initial")
      expect(row.audited_context[:ids]).to eq([1, 2])
    ensure
      connection.drop_table(:event_post_audits, if_exists: true)
    end
  end

  it "isolates nested explicit events from later mutations without losing metadata" do
    configure_payloads
    post = EventPost.create!(title: "old")
    labels = ["first"]
    EventPostAudit.batch_insert do
      post.title = "second"
      EventPostAudit.batch_insert([post], context: {labels: labels})
      labels.clear
      post.title << " pending"
    end
    row = EventPostAudit.last
    expect(row.audited_context[:labels]).to eq(["first"])
    expect(row.audited_changes["title"]).to eq(%w[old second])
    expect(row.created_at).to be_present
  end

  it "numbers a nested explicit audit by source even when the actor changes" do
    post = Post.create!(title: "old")
    actor = Post.create!(title: "actor")
    ActiveVersion::RequestStore.audited_user = actor
    post.title = "new"
    PostAudit.batch_insert { PostAudit.batch_insert([post]) }
    expect(post.audits.ascending.last).to have_attributes(version: 2, user_id: actor.id, user_type: "Post")
  ensure
    ActiveVersion::RequestStore.audited_user = nil
  end

  it "rolls back captured source edits when the destination rejects a value" do
    EventPost.has_audits(as: EventPostAudit)
    post = EventPost.create!(title: "old")
    rejecting_type = Class.new(ActiveRecord::Type::Text) do
      def serialize(value)
        raise ArgumentError, "unsupported change" if value.to_s.include?("invalid")
        super
      end
    end
    EventPostAudit.attribute :audited_changes, rejecting_type.new
    expect {
      EventPostAudit.batch_insert { post.update!(title: "invalid") }
    }.to raise_error(ArgumentError, "unsupported change")
    expect(post.reload.title).to eq("old")
    expect(post.audits.count).to eq(1)
  end
end
