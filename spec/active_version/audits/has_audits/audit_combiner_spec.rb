require "spec_helper"
require "support/database"
require "support/models"
require "support/integration_helpers"

RSpec.describe ActiveVersion::Audits::HasAudits::AuditCombiner, type: :integration do
  before(:all) do
    DatabaseHelper.setup
  end

  after(:all) do
    DatabaseHelper.teardown
  end

  before do
    cleanup_test_data
    reset_active_version_context
  end

  [3, -3, "3", -> { 3 }, :retention_limit, :global].each do |limit|
    it "keeps the most recent three changes with #{limit.is_a?(Proc) ? "a callable" : limit} as the limit" do
      original = ActiveVersion.config.max_audits
      ActiveVersion.config.max_audits = 3 if limit == :global
      model = Class.new(Post) do
        has_audits as: PostAudit, max_audits: (limit unless limit == :global), class_name: "Post"

        def self.retention_limit = 3
      end
      post = model.create!(title: "A")
      post.audits.load
      %w[B C D E].each { |title| post.update!(title: title) }

      expect(post.active_audits.map(&:version).sort).to eq([3, 4, 5])
      expect(post.audits.ascending.map(&:new_attributes).first(2)).to eq([{}, {}])
      expect(post.audits.ascending.first.comment).to include("[COMBINED]")
      expect(post.audit_revision(version: 3).title).to eq("C")
    ensure
      ActiveVersion.config.max_audits = original
    end
  end
end
