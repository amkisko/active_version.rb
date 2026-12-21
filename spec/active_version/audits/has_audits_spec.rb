require "spec_helper"

RSpec.describe ActiveVersion::Audits::HasAudits do
  let(:model_class) do
    Class.new(ApplicationRecord) do
      include ActiveVersion::Audits::HasAudits

      self.table_name = "posts"
      def self.name
        "Post"
      end
    end
  end

  describe ".audit_record?" do
    it "returns false" do
      expect(model_class.audit_record?).to be false
    end
  end

  describe ".audit_class" do
    it "resolves {name}Audit via naming convention when :as is not set" do
      expect(model_class.audit_class).to eq(PostAudit)
    end

    it "returns nil when no matching audit class exists" do
      klass = Class.new(ApplicationRecord) do
        include ActiveVersion::Audits::HasAudits

        self.table_name = "posts"
        def self.name
          "TotallyNoAuditModel"
        end
      end
      expect(klass.audit_class).to be_nil
    end
  end

  describe ".has_audits" do
    it "defines has_audits class method" do
      expect(model_class).to respond_to(:has_audits)
    end
  end

  describe ".without_auditing" do
    it "defines without_auditing class method" do
      expect(model_class).to respond_to(:without_auditing)
    end
  end

  %i[audit_sql audit_revision audit_revision_at own_and_associated_audits without_auditing].each do |method|
    it "exposes ##{method} on the source" do
      expect(model_class.public_method_defined?(method)).to be(true)
    end
  end
end
