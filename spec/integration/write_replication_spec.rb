# frozen_string_literal: true

require "spec_helper"
require "support/database"
require "support/models"
require_relative "write_replication/fixtures"

RSpec.describe "ActiveVersion write replication", type: :integration do
  before(:all) do
    WriteReplicationFixtures.setup
  end

  after(:all) do
    WriteReplicationFixtures::TABLES.each do |table|
      ActiveRecord::Base.connection.drop_table(table, if_exists: true)
    end
    DatabaseHelper.teardown
  end

  around do |example|
    locales = I18n.available_locales
    I18n.available_locales = [:en, :fi]
    example.run
  ensure
    I18n.available_locales = locales
  end

  before do
    WriteReplicationFixtures::TABLES.each do |table|
      ActiveRecord::Base.connection.execute("DELETE FROM #{table}")
    end
  end

  it "stores the associated parent on callback writes" do
    firm = Firm.create!(name: "North")
    membership = FirmMembership.create!(firm: firm, role: "member")
    event = membership.audits.last

    expect([event.associated_id, event.associated_type]).to eq([firm.id, "Firm"])
    expect(FirmMembershipAudit.where(associated_id: firm.id, associated_type: "Firm")).to include(event)
  end

  it "includes the associated parent in generated audit SQL" do
    firm = Firm.create!(name: "North")
    membership = FirmMembership.create!(firm: firm, role: "member")

    FirmMembershipAudit.connection.execute(membership.audit_sql)
    expect(membership.audits.find_by!(version: 2).associated).to eq(firm)
  end

  it "stores the associated parent on batch writes" do
    firm = Firm.create!(name: "North")
    membership = FirmMembership.create!(firm: firm, role: "member")

    FirmMembershipAudit.batch_insert([membership], allow_saved: true)
    batched = membership.audits.find_by!(version: 2)
    expect([batched.associated_id, batched.associated_type]).to eq([firm.id, "Firm"])
  end

  it "captures reassignment in order and ignores unsaved edits on destroy" do
    first = Firm.create!
    second = Firm.create!
    FirmMembershipAudit.batch_insert do
      membership = FirmMembership.create!(firm: first)
      membership.update!(firm: second)
      membership.firm = first
      membership.destroy!
    end

    expect(FirmMembershipAudit.order(:version).pluck(:action, :associated_id)).to eq(
      [["create", first.id], ["update", second.id], ["destroy", second.id]]
    )
  end

  it "uses the stored parent for a partial update without loading each parent" do
    firm = Firm.create!
    membership = FirmMembership.create!(firm: firm)
    FirmMembership.select(:id, :role).find(membership.id).update!(role: "lead")
    membership.reload.strict_loading!
    FirmMembershipAudit.batch_insert([membership], allow_saved: true)
    expect(membership.audits.order(:version).pluck(:associated_id)).to eq([firm.id] * 3)
  end

  it "keeps the parent on a full write of a partial projection" do
    previous = FirmMembership.partial_updates
    FirmMembership.partial_updates = false
    membership = FirmMembership.create!(firm: Firm.create!)
    FirmMembership.select(:id, :role).find(membership.id).update!(role: "lead")
    expect(membership.audits.find_by!(version: 2).associated).to eq(membership.firm)
  ensure
    FirmMembership.partial_updates = previous
  end

  it "does not lose an audit if its destination lacks optional metadata columns" do
    ActiveVersion::RequestStore.audited_user = Firm.create!
    ActiveVersion.with_context({reason: "correction"}) do
      entry = Entry.create!(title: "Source")
      entry.audit_comment = "Correction"
      entry.update!(title: "Corrected")
      EntryAudit.connection.execute(entry.audit_sql)
      EntryAudit.batch_insert([entry], allow_saved: true)
      EntryAudit.batch_insert { entry.update!(title: "Final") }
      expect(entry.audits.order(:version).pluck(:version)).to eq([1, 2, 3, 4, 5])
    end
  ensure
    ActiveVersion::RequestStore.audited_user = nil
  end

  it "writes an audit when the destination stores only created_at" do
    ledger = Ledger.create!(name: "Cash")

    expect(ledger.audits.count).to eq(1)
    expect(ledger.audits.last.audited_changes["name"]).to eq("Cash")
    expect(ledger.audits.last.created_at).to be_present
  end

  it "finds its own and related rows through a mapped association" do
    ledger = Ledger.create!
    child = Ledger.create!(owner: ledger)
    Ledger.create!
    expect(ledger.own_and_associated_audits).to contain_exactly(ledger.audits.first, child.audits.first)
    expect(child.audits.first.parent).to eq(ledger)
  end

  it "honors a scoped association method that returns a different parent" do
    membership = FirmMembership.create!(firm: Firm.create!)
    parent = Firm.create!
    membership.reporting_firm = parent
    FirmMembership.with_audited_options(associated_with: :reporting_firm) do
      membership.update!(role: "lead")
    end
    expect(membership.audits.find_by!(version: 2).associated).to eq(parent)
  end

  it "uses mapped polymorphic keys and only available timestamps in all SQL paths" do
    firm = Firm.create!
    ledger = Ledger.without_auditing { Ledger.create!(name: "Cash", owner: firm) }
    LedgerAudit.connection.execute(ledger.audit_sql)
    LedgerAudit.batch_insert([ledger], allow_saved: true)
    LedgerAudit.batch_insert { ledger.update!(owner: nil) }

    expect(ledger.audits.order(:version).pluck(:parent_id, :parent_type)).to eq(
      [[firm.id, "Firm"], [firm.id, "Firm"], [nil, nil]]
    )
    expect(ledger.audits.pluck(:created_at)).to all(be_present)
  end

  it "keeps nested translations, including the default locale" do
    entry = Entry.new(title: "Source")
    entry.translations.build(locale: I18n.default_locale, title: "Nested default")
    entry.translations.build(locale: "fi", title: "Nested other")
    entry.save!

    expect(entry.reload.translations.pluck(:locale, :title)).to contain_exactly(
      [I18n.default_locale.to_s, "Nested default"],
      ["fi", "Nested other"]
    )
  end

  it "keeps an explicit default when another locale is saved first" do
    entry = Entry.create!(title: "Source", translations_attributes: [
      {locale: "fi", title: "Other"}, {locale: "en", title: "Explicit"}
    ])
    expect(entry.reload.translations.order(:locale).pluck(:title)).to eq(["Explicit", "Other"])
    expect(EntryTranslationAudit.pluck(:associated_id)).to eq([entry.id, entry.id])
  end

  it "adds a missing default without losing the nested translation or its audit" do
    entry = Entry.new(title: "Source", create_marker: true)
    other = entry.translations.build(locale: "fi", title: "Other")
    entry.save!

    expect(other).to be_persisted
    expect(entry.marker_created).to be(true)
    expect(entry.translations.order(:locale).pluck(:title)).to eq(["Source", "Other"])
    expect(EntryTranslationAudit.order(:auditable_id).pluck(:auditable_id)).to eq(entry.translations.order(:id).ids)
  end

  it "runs the source after_commit create hook after the default translation write" do
    entry = Entry.create!(title: "Source", create_marker: true)

    expect(entry.marker_created).to eq(true)
  end

  it "keeps the create callback on the original instance when Rails selects the last writer" do
    previous = Entry.run_commit_callbacks_on_first_saved_instances_in_transaction
    Entry.run_commit_callbacks_on_first_saved_instances_in_transaction = false
    entry = Entry.create!(title: "Source", create_marker: true)
    expect(entry.marker_created).to be(true)
  ensure
    Entry.run_commit_callbacks_on_first_saved_instances_in_transaction = previous
  end

  it "keeps a loaded collection in sync without reading back a default for each nested row" do
    entry = Entry.new(title: "Source")
    entry.translations.load
    %w[fi sv de].each { |locale| entry.translations.build(locale: locale, title: locale) }
    loaded = 0
    listener = lambda do |*args|
      payload = args.last
      loaded += payload[:record_count] if payload[:class_name] == "EntryTranslation"
    end
    ActiveSupport::Notifications.subscribed(listener, "instantiation.active_record") { entry.save! }
    expect(entry.translations.map(&:locale)).to contain_exactly("en", "fi", "sv", "de")
    expect(loaded).to eq(0)
  end

  it "rolls back nested rows and audits together and can retry the same entry" do
    entry = Entry.new(title: "Source", create_marker: true)
    entry.translations.build(locale: "fi", title: "Other")
    Entry.transaction do
      entry.save!
      raise ActiveRecord::Rollback
    end
    expect([Entry.count, EntryAudit.count, EntryTranslation.count, EntryTranslationAudit.count]).to eq([0, 0, 0, 0])
    expect(entry.marker_created).to be_nil
    entry.save!
    expect(entry.translations.order(:locale).pluck(:title)).to eq(["Source", "Other"])
    expect(EntryTranslationAudit.pluck(:associated_id)).to eq([entry.id, entry.id])
  end
end
