# frozen_string_literal: true

module WriteReplicationFixtures
  TABLES = %i[firm_membership_audits firm_memberships firms ledger_audits ledgers
    entry_translation_audits entry_audits entry_translations entries].freeze

  def self.setup
    DatabaseHelper.setup
    ActiveRecord::Schema.define(verbose: false) do
      create_table :firms, force: :cascade do |t|
        t.string :name
        t.timestamps
      end

      create_table :firm_memberships, force: :cascade do |t|
        t.references :firm, null: false
        t.string :role
        t.timestamps
      end

      create_table :ledgers, force: :cascade do |t|
        t.references :owner, polymorphic: true
        t.string :name
        t.timestamps
      end

      create_table :entries, force: :cascade do |t|
        t.string :title
        t.timestamps
      end

      create_table :entry_translations, force: :cascade do |t|
        t.references :entry, null: false
        t.string :locale, null: false
        t.string :title
        t.timestamps
      end
      add_index :entry_translations, [:entry_id, :locale], unique: true

      %i[firm_membership_audits ledger_audits entry_audits entry_translation_audits].each do |table|
        create_table table, force: :cascade do |t|
          t.references :auditable, polymorphic: true, null: false
          t.references :associated, polymorphic: true if %i[firm_membership_audits entry_translation_audits].include?(table)
          t.references :parent, polymorphic: true if table == :ledger_audits
          t.string :action, null: false
          t.text :audited_changes
          t.integer :version, null: false
          t.datetime :created_at
          t.datetime :updated_at unless table == :ledger_audits
        end
      end
    end
  end
end

class FirmMembershipAudit < ApplicationRecord
  self.table_name = "firm_membership_audits"
  include ActiveVersion::Audits::AuditRecord
end

class LedgerAudit < ApplicationRecord
  self.table_name = "ledger_audits"
  include ActiveVersion::Audits::AuditRecord

  configure_audit associated_column: :parent_id
end

class EntryAudit < ApplicationRecord
  self.table_name = "entry_audits"
  include ActiveVersion::Audits::AuditRecord
end

class EntryTranslationAudit < ApplicationRecord
  self.table_name = "entry_translation_audits"
  include ActiveVersion::Audits::AuditRecord
end

class EntryTranslation < ApplicationRecord
  self.table_name = "entry_translations"
  include ActiveVersion::Translations::TranslationRecord
  include ActiveVersion::Audits::HasAudits

  has_audits as: EntryTranslationAudit, associated_with: :entry
end

class Firm < ApplicationRecord
  self.table_name = "firms"
end

class FirmMembership < ApplicationRecord
  self.table_name = "firm_memberships"
  belongs_to :firm
  attr_accessor :reporting_firm
  include ActiveVersion::Audits::HasAudits

  has_audits as: FirmMembershipAudit, associated_with: :firm
end

class Ledger < ApplicationRecord
  self.table_name = "ledgers"
  belongs_to :owner, polymorphic: true, optional: true
  include ActiveVersion::Audits::HasAudits

  has_audits as: LedgerAudit, associated_with: :owner
end

class Entry < ApplicationRecord
  self.table_name = "entries"
  include ActiveVersion::Translations::HasTranslations
  include ActiveVersion::Audits::HasAudits

  has_translations
  has_audits as: EntryAudit

  attr_accessor :create_marker, :marker_created
  after_commit :record_marker, on: :create, if: :create_marker

  def record_marker
    self.marker_created = translations.exists?(locale: I18n.default_locale)
  end
end
