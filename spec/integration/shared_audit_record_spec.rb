require "spec_helper"

RSpec.describe "Shared audit records", type: :integration do
  before(:all) do
    DatabaseHelper.setup
    Post.connection.create_table(:shared_items) { |table| table.string :title }
  end

  after(:all) do
    Post.connection.drop_table(:shared_items)
    DatabaseHelper.teardown
  end

  around do |example|
    config = ActiveVersion.config
    original = config.default_audit_class
    optional = config.audit_auditable_optional
    config.default_audit_class = "Audit"
    example.run
  ensure
    config.default_audit_class = original
    config.audit_auditable_optional = optional
  end

  before do
    stub_const("Audit", Class.new(ApplicationRecord))
    Audit.table_name = "post_audits"
    Audit.delete_all
    stub_const("Article", Class.new(ApplicationRecord))
    Article.table_name = "shared_items"
  end

  it "reads the owner of an update written to the default destination" do
    Audit.include(ActiveVersion::Audits::AuditRecord)
    Article.has_audits
    article = Article.create!(title: "initial")
    article.update!(title: "edited")

    audit = Audit.updates.first!
    expect([audit.auditable_type, audit.auditable_id]).to eq(["Article", article.id])
    expect(audit.auditable).to eq(article)
    expect(Audit.new).not_to be_valid
  end

  it "uses the registered model when an explicit destination has no matching model" do
    stub_const("ActivityAudit", Class.new(ApplicationRecord))
    ActivityAudit.table_name = "post_audits"
    ActivityAudit.include(ActiveVersion::Audits::AuditRecord)
    Article.has_audits(as: ActivityAudit)
    article = Article.create!(title: "initial")

    expect(ActivityAudit.first!.auditable).to eq(article)
  end

  it "preloads different types with the same id and respects optional owners" do
    ActiveVersion.config.audit_auditable_optional = true
    Audit.include(ActiveVersion::Audits::AuditRecord)
    Article.has_audits
    stub_const("Draft", Class.new(ApplicationRecord))
    Draft.table_name = "shared_items"
    Draft.has_audits
    article = Article.create!(title: "initial")
    draft = Draft.find(article.id)
    draft.update!(title: "edited")

    rows = Audit.order(:id).strict_loading.preload(:auditable).to_a
    expect(rows.map(&:auditable)).to eq([article, draft])
    expect(Audit.new).to be_valid
  end
end
