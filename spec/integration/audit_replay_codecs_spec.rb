require "spec_helper"

RSpec.describe "Audit replay with column codecs", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
    stub_const("ReplayPost", Class.new(ApplicationRecord))
    stub_const("ReplayPostAudit", Class.new(ApplicationRecord))
    ReplayPost.table_name = "posts"
    ReplayPostAudit.table_name = "post_audits"
    ReplayPost.serialize :body, coder: JSON
    ReplayPostAudit.include(ActiveVersion::Audits::AuditRecord)
    ReplayPost.include(ActiveVersion::Audits::HasAudits)
  end

  def encrypt_payloads
    key = ActiveRecord::Encryption::Key.new(SecureRandom.random_bytes(32))
    provider = ActiveRecord::Encryption::KeyProvider.new(key)
    ReplayPostAudit.encrypts :audited_changes, :audited_context, key_provider: provider
  end

  def vary_encoding
    provider = Class.new do
      def dump(value)
        @sequence = @sequence.to_i + 1
        JSON.generate([@sequence, value])
      end

      def load(value)
        JSON.parse(value).last if value
      end
    end
    ReplayPostAudit.register_storage_provider(:numbered, provider.new)
    ReplayPostAudit.configure_audit(storage: :numbered)
  end

  def vary_column_encoding
    type = Class.new(ActiveRecord::Type::Json) do
      def serialize(value)
        @sequence = @sequence.to_i + 1
        super([@sequence, value]) if value
      end

      def deserialize(value)
        super&.last
      end
    end
    ReplayPostAudit.attribute :audited_changes, type.new
  end

  [:plain, :encrypted, :numbered, :custom_json].product([1, 2, 3]).each do |storage, limit|
    it "preserves every retained state under #{storage} storage with limit #{limit}" do
      encrypt_payloads if storage == :encrypted
      vary_encoding if storage == :numbered
      vary_column_encoding if storage == :custom_json
      ReplayPost.has_audits(as: ReplayPostAudit, max_audits: limit)
      post = ReplayPost.new(title: "first", body: [nil, false], status: "draft")
      expected = {}
      [nil, false, [], ["a", "b"], {"nested" => ["x", nil]}, "last"].each_with_index do |value, index|
        post.body = value
        post.title = "step #{index}"
        post.audit_context = {step: index}
        post.audit_context[:origin] = "first" if index.zero?
        post.save!
        expected[index + 1] = post.reload.attributes.slice("title", "body", "status")
        retained = post.active_audits.sort_by(&:version)
        expect(retained.map(&:version)).to eq(expected.keys.last(limit))
        expect(retained.first.audited_context[:origin]).to eq("first")
        retained.each do |row|
          state = expected.fetch(row.version)
          expect(post.audit_revision(version: row.version)).to have_attributes(state)
          expect(post.audit_revision_at(row.created_at)).to have_attributes(state)
          expect(row.revision).to have_attributes(state)
        end
      end
    end
  end

  it "does not fill an excluded historical field from the current source" do
    ReplayPost.has_audits(as: ReplayPostAudit, except: :body)
    post = ReplayPost.create!(title: "old", body: ["initial"])
    event = post.audits.first
    post.update!(title: "new", body: ["current only"])
    historical = event.revision
    expect(historical.body).to be_nil
    expect(historical).to have_attributes(id: post.id, title: "old")
    expect(historical).to be_readonly
    expect(historical.audit_version).to eq(1)
  end

  it "keeps discarded events empty through the event reader" do
    ReplayPost.has_audits(as: ReplayPostAudit, max_audits: 1)
    post = ReplayPost.create!(title: "first")
    post.update!(title: "current", body: ["current"])
    post.update!(title: "last")
    discarded = post.audits.ascending.second
    blank = {title: nil, body: nil, audit_version: discarded.version}
    expect(discarded.revision).to have_attributes(blank)
    expect(post.audit_revision(version: discarded.version)).to have_attributes(blank)
    expect(post.audit_revision_at(discarded.created_at)).to have_attributes(blank)
  end

  it "does not apply an application setter twice when replaying a stored value" do
    ReplayPost.define_method(:title=) { |value| self[:title] = "saved #{value}" }
    ReplayPost.has_audits(as: ReplayPostAudit)
    post = ReplayPost.create!(title: "once")
    expect(post.audit_revision(version: 1).title).to eq("saved once")
    expect(post.audits.last.revision.title).to eq("saved once")
  end

  it "rolls back both compaction updates if saving the marker fails in silent mode" do
    reject_marker = Class.new(ActiveRecord::Type::Text) do
      def serialize(value)
        raise ArgumentError, "unsupported marker" if value&.start_with?("[COMBINED]")
        super
      end
    end
    ReplayPostAudit.attribute :comment, reject_marker.new
    ReplayPost.has_audits(as: ReplayPostAudit, max_audits: 1, error_behavior: :silent)
    post = ReplayPost.create!(title: "A", body: ["kept"])
    post.update!(title: "B")
    expect(post.reload.title).to eq("B")
    rows = post.audits.ascending.to_a
    expect(rows.size).to eq(2)
    expect(rows.first.new_attributes["body"]).to eq(["kept"])
    expect(rows.last.audited_changes).to eq("title" => %w[A B])
  end

  it "keeps unreadable payload contents out of debug diagnostics" do
    log = StringIO.new
    allow(ActiveVersion).to receive(:logger).and_return(Logger.new(log))
    ReplayPost.has_audits(as: ReplayPostAudit)
    post = ReplayPost.create!(title: "initial")
    post.audits.update_all(audited_changes: "{private-field")
    expect(post.audits.first.audited_changes).to eq("{private-field")
    expect(log.string).not_to include("private-field")
  end

  [1, 2].each do |skipped|
    it "keeps both events when the database skips the update of version #{skipped}" do
      connection = ReplayPostAudit.connection
      if connection.adapter_name == "SQLite"
        connection.execute <<~SQL
          CREATE TEMP TRIGGER skip_merge BEFORE UPDATE ON post_audits
          WHEN OLD.version = #{skipped} BEGIN SELECT RAISE(IGNORE); END
        SQL
      else
        connection.execute <<~SQL
          CREATE OR REPLACE FUNCTION pg_temp.skip_merge() RETURNS trigger
          LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$
        SQL
        connection.execute <<~SQL
          CREATE TRIGGER skip_merge BEFORE UPDATE ON post_audits FOR EACH ROW
          WHEN (OLD.version = #{skipped}) EXECUTE FUNCTION pg_temp.skip_merge()
        SQL
      end
      ReplayPost.has_audits(as: ReplayPostAudit, max_audits: 1, error_behavior: :silent)
      post = ReplayPost.create!(title: "A", body: ["kept"])
      post.update!(title: "B")
      expect(post.audits.ascending.map(&:audited_changes)).to match([
        a_hash_including("body" => ["kept"]), {"title" => %w[A B]}
      ])
    ensure
      suffix = " ON post_audits" unless connection.adapter_name == "SQLite"
      connection.execute("DROP TRIGGER IF EXISTS skip_merge#{suffix}")
    end
  end
end
