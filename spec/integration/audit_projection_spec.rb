require "spec_helper"

RSpec.describe "Audit projections", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  def write_event(post, path, action)
    destroy = action == :destroy
    case path
    when :single
      PostAudit.connection.execute(post.audit_sql(destroy: destroy))
    when :batch
      PostAudit.batch_insert([post], force: true, destroy: destroy)
    when :captured
      PostAudit.batch_insert { destroy ? post.destroy! : post.save! }
    when :callback
      destroy ? post.destroy! : post.save!
    end
  end

  def projected_events(path, private_value, id)
    post = Post.new(id: id, title: "A", body: private_value, status: private_value)
    write_event(post, path, :create)
    Post.without_auditing { post.save! } if post.new_record?
    post.assign_attributes(title: "B", body: private_value.upcase, status: private_value.upcase)
    write_event(post, path, :update)
    Post.without_auditing { post.save! } if post.changed?
    write_event(post, path, :destroy)
    PostAudit.where(auditable_id: id).ascending.map { |row| [row.action, row.audited_changes] }
  end

  [:callback, :captured, :single, :batch].each do |path|
    it "stores only the allowed projection on #{path} create, update and destroy" do
      Post.with_audited_options(only: [:title, :body, :status], except: :body, redacted: :status) do
        first = projected_events(path, "first", 9001)
        second = projected_events(path, "second", 9002)
        expect(first).to eq(second)
        mask = "[REDACTED]"
        expect(first).to eq([
          ["create", {"title" => "A", "status" => mask}],
          ["update", {"title" => ["A", "B"], "status" => [mask, mask]}],
          ["destroy", {"title" => "B", "status" => mask}]
        ])
      end
    end
  end

  it "conceals the size of redacted collections while preserving update pairs" do
    source = Class.new(ApplicationRecord) do
      self.table_name = "posts"
      serialize :body, coder: JSON
      include ActiveVersion::Audits::HasAudits

      has_audits as: PostAudit, class_name: "Post", redacted: :body
    end
    histories = [[], %w[a b], %w[a b c]].map do |items|
      record = source.create!(title: "A", body: items)
      record.update!(body: ["replacement"])
      record.destroy!
      PostAudit.where(auditable_id: record.id).ascending.map { |row| row.audited_changes["body"] }
    end
    mask = "[REDACTED]"
    expect(histories).to all(eq([mask, [mask, mask], mask]))
  end

  it "retains one mask for an encrypted collection and a redacted enum through compaction" do
    original = ActiveVersion.config.store_synthesized_enums
    ActiveVersion.config.store_synthesized_enums = false
    source = Class.new(ApplicationRecord) do
      self.table_name = "posts"
      serialize :body, coder: JSON
      enum :status, {open: "o", closed: "c"}, prefix: true
      def encrypted_attributes = [:body]

      include ActiveVersion::Audits::HasAudits

      has_audits as: PostAudit, class_name: "Post", redacted: :status, max_audits: 1
    end
    record = source.create!(title: "A", body: %w[a b c], status: :open)
    expected = {"body" => "[FILTERED]", "status" => "[REDACTED]"}
    expect(record.audits.last.new_attributes).to include(expected)
    record.update!(title: "B")
    expect(record.audits.last.new_attributes).to include(expected)
    record.destroy!
    expect(PostAudit.where(auditable_id: record.id).ascending.last.new_attributes).to include(expected)
  ensure
    ActiveVersion.config.store_synthesized_enums = original
  end

  it "reconstructs retained versions and times without instantiating the discarded prefix" do
    post = Post.create!(title: "A", body: "old")
    Post.with_audited_options(max_audits: 2) do
      10.times { |step| post.update!(title: step.to_s) }
    end
    cutoff = post.audits.ascending.last.created_at
    count = 0
    listener = lambda do |*args|
      event = args.last
      count += event[:record_count] if event[:class_name] == "PostAudit"
    end
    ActiveSupport::Notifications.subscribed(listener, "instantiation.active_record") do
      expect(post.audit_revision(version: 11)).to have_attributes(title: "9", body: "old")
      expect(post.audit_revision_at(cutoff)).to have_attributes(title: "9", body: "old")
    end
    expect(count).to be <= 4
    expect(post.audit_revision(version: 0)).to be_nil
    expect(post.audit_revision(version: 1)).to have_attributes(title: nil, body: nil)
  end

  [:input, :reader, :base, :override, :scoped_input].each do |source|
    it "keeps exclusions after mutating the #{source}" do
      stub_const("FilteredPost", Class.new(ApplicationRecord))
      FilteredPost.table_name = "posts"
      FilteredPost.include(ActiveVersion::Audits::HasAudits)
      field = +"body"
      scoped = [:override, :scoped_input].include?(source)
      FilteredPost.has_audits(as: PostAudit, except: scoped ? [] : [field])
      options = scoped ? {except: [field]} : {}
      FilteredPost.with_audited_options(options) do
        case source
        when :input, :scoped_input then field.replace("title")
        when :base then FilteredPost.audited_options_without_thread_local[:except].clear
        when :reader then FilteredPost.audited_options[:except].first.replace("title")
        when :override then FilteredPost.audited_options[:except].clear
        end
        post = FilteredPost.create!(title: "visible", body: "excluded")
        expect(post.audits.first.audited_changes.slice("title", "body")).to eq("title" => "visible")
      end
    end
  end
end
