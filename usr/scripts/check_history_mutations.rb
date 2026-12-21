# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

# Each mutation runs in a fresh Ruby process against a disposable library copy.
# A boot error, missing example or unrelated exception cannot count as detection.
RUNNER = <<~RUBY_CODE
  $LOAD_PATH.unshift(ENV.fetch("MUTANT_LIB"))
  require "rspec/core"
  require "spec_helper"
  require "support/database"
  expected = File.join(ENV.fetch("MUTANT_LIB"), "active_version.rb")
  abort "wrong library" unless $LOADED_FEATURES.any? { |file| file.end_with?("/active_version.rb") && File.identical?(file, expected) }
  def DatabaseHelper.establish_test_connection
    ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
  end
  exit RSpec::Core::Runner.run(ARGV)
RUBY_CODE

MUTATIONS = [
  ["discarded version", "audits/has_audits", "ordered.reverse_order.limit(1)", "ordered.limit(1)",
    "audit_replay_codecs", "keeps discarded events empty"],
  ["custom JSON marker", "audits/has_audits/audit_combiner", "type.instance_of?(ActiveRecord::Type::Json)", "type.is_a?(ActiveRecord::Type::Json)",
    "audit_replay_codecs", "under custom_json storage with limit 1"],
  ["encoded markers", "audits/has_audits/audit_combiner", ".reject { |row| row.audited_changes == {} }", "",
    "audit_replay_codecs", "under encrypted storage with limit 1"],
  ["compaction savepoint", "audits/has_audits/audit_combiner", "klass.transaction(requires_new: true)", "klass.transaction",
    "audit_replay_codecs", "rolls back both compaction updates"],
  ["skipped merge", "audits/has_audits/audit_combiner", "unless updated == 1", "if false",
    "audit_replay_codecs", "skips the update of version 2"],
  ["replayed writer", "audits/has_audits", "revision[name] = value", "revision.public_send(name.to_s + \"=\", value)",
    "audit_replay_codecs", "does not apply an application setter twice"],
  ["current source leak", "audits/audit_record", "auditable_record.class.revision_with(attributes, id: auditable_record.id)", "auditable_record.dup",
    "audit_replay_codecs", "does not fill an excluded historical field"],
  ["override alias", "audits/has_audits", "safe_dup_audited_option_value(current_audited_options)", "current_audited_options",
    "audit_projection", "keeps exclusions after mutating the override"],
  ["debug contents", "audits/audit_record/serializers", "Json] failed to parse audit payload (\#{error.class})", "Json] failed to parse audit payload (\#{error.message})",
    "audit_replay_codecs", "keeps unreadable payload contents"],
  ["destination encryption", "history_sql", "value = row[column]",
    'value = row[column]; next adapter.quote(value) if column == "label"', "history_codecs", "protects a text-only batch"],
  ["mirror array", "audits/has_audits/audit_writer", "update && value.is_a?(Array)", "value.is_a?(Array)",
    "history_codecs", "distinguishes stored arrays"],
  ["revision isolation", "revisions/sql_builder", "attributes = attributes.deep_dup", "",
    "history_codecs", "keeps captured collections"],
  ["audit context isolation", "audits/sql_builder", "identity.deep_dup, values.deep_dup", "identity.deep_dup, values",
    "audit_payload_writers", "captures changes and nested context"],
  ["audit SQL owner", "audits/has_audits", "audit_class.where(owner).maximum(version_column)", "audits.maximum(version_column)",
    "history_identity_writers", "maximum in generated audit SQL"],
  ["revision SQL owner", "revisions/has_revisions", "attributes.merge!(identity)", "attributes.merge!(active_version_revision_identity_map)",
    "history_identity_writers", "owner together on a generated upsert"],
  ["swallowed rollback", "history_transactions", ", ActiveRecord::TransactionRollbackError", "",
    "../active_version/error_handling", "transaction rollback during PostRevision insertion"],
  ["pending key", "identity", "unless record.id == record.id_in_database", "if false",
    "history_identity_writers", "pending primary key for audit_batch"],
  ["repeated owner", "identity", "copies.fetch(id).each", "copies.fetch(id).first(1).each",
    "history_identity_writers", "checks every input copy"],
  ["snapshot owner", "revisions/has_revisions/revision_manipulation", "|| stored_revision_version(identity)", "|| stored_revision_version",
    "history_identity_writers", "single resolved identity for the snapshot with merge=false"],
  ["timestamp-only redo", "revisions/has_revisions", "changed_attribute_names_to_save - timestamp_attributes_for_update_in_model", "changed_attribute_names_to_save",
    "full_row_writes", "timestamp-only full save"],
  ["branch preimage", "revisions/has_revisions", "if stored&.key?(column)", "if false",
    "revision_boundaries", "unversioned peer edit"],
  ["full write", "audits/has_audits/change_filters", "unless partial_updates?", "if false",
    "full_row_writes", "overwritten field even"],
  ["unloaded snapshot", "history_transactions", "partial_updates? && columns.all? { |name| has_attribute?(name) }", "partial_updates?",
    "translations", "unloaded translated field"],
  ["unsaved destroy", "audits/has_audits/audit_callbacks", "audited_attributes(destroying: true)", "audited_attributes",
    "audit_callbacks", "unsaved fields"],
  ["audit event identity", "audits/audit_record/callbacks", "options[:identity_resolver] || source.primary_key", "source.primary_key",
    "configurable_identity", "custom audit identity resolver"],
  ["order", "audits/sql_builder", "capture.events.filter_map", "capture.events.reverse.filter_map",
    "audit_history", "keeps inner and outer changes"],
  ["rollback", "audits/sql_builder", "event.clear", "event",
    "audit_batch_writers", "discards inner callbacks"],
  ["version", "audits/sql_builder", "version += 1", "version += 2",
    "audit_history", "A B C in flat mode"],
  ["exclusion", "audits/has_audits/change_filters", "values.slice(*options[:only]).except(*options[:except])", "values.slice(*options[:only])",
    "audit_projection", "allowed projection on single"],
  ["redaction", "audits/has_audits/change_filters", "attrs: options[:redacted]", "attrs: []",
    "audit_projection", "allowed projection on batch"],
  ["collection size", "audits/has_audits/change_filters", "pairs ? [placeholder, placeholder] : placeholder",
    "Array === audited_changes[attr] ? audited_changes[attr].map { placeholder } : placeholder",
    "audit_projection", "conceals the size"],
  ["identity", "audits/has_audits/audit_combiner", "identity = active_version_audit_identity_map",
    'identity = active_version_audit_identity_map.except("auditable_tenant_id")',
    "configurable_identity", "supports composite identity across"],
  ["replay", "audits/audit_record", "? value.last : value", "? value.first : value",
    "audit_history", "A B C in normal mode"],
  ["pending translation owner", "translations/has_translations", " || !identity.all? { |key, value| row[key] == value }", "",
    "translations", "pending copy reassigned"],
  ["translation scope", "translations/has_translations", ".where(table => {translation_class.locale_column_name => locale})", "",
    "translations", "existing locale restrictions"],
  ["caller scope", "translations/has_translations", ".where(table => {translation_class.locale_column_name => locale})",
    ".merge(translation_class.for_locale(locale))", "translations", "existing locale restrictions"],
  ["redo rollback", "revisions/has_revisions/revision_manipulation",
    "transaction(requires_new: true) do\n            lock_revision_source!",
    "transaction do\n            lock_revision_source!", "revision_boundaries", "rolls redo back"],
  ["undo extension", "revisions/has_revisions/revision_manipulation", "if step == :undo && @active_version_pointer", "if false",
    "revision_boundaries", "peer extension during another undo!"],
  ["redo slot reuse", "revisions/has_revisions/revision_manipulation", "revision_branch(version, lock: true) == selected",
    "revision_branch(version, lock: true).size == selected.size", "revision_boundaries", "replaced middle row"],
  ["revision policy", "revisions/has_revisions/revision_manipulation", "columns - options[:except]", "columns",
    "revision_writers", "snapshot fields for explicit"],
  ["revision rollback", "revisions/sql_builder", "version - 1].min", "version].min",
    "revision_writers", "discards rolled back captures"],
  ["aborted destroy", "history_transactions", "raise ActiveRecord::Rollback unless yield", "yield",
    "revision_boundaries", "destroy aborts in an outer transaction"],
  ["implicit upsert", "revisions/has_revisions", "stored_revision_version(identity) + 1", "current_version + 1",
    "revision_boundaries", "implicit SQL version"],
  ["unchanged", "revisions/has_revisions", "return if partial_updates? && !has_changes_to_save?", "",
    "revision_traces", "branch after every step with seed 1730"]
].freeze

def run_example(directory, file, filter)
  result = File.join(directory, "report.json")
  lib = File.join(directory, "lib")
  environment = {"MUTANT_LIB" => lib, "POLYRUN_COVERAGE_DISABLE" => "1", "HISTORY_SEED" => "1729"}
  File.write(result, "")
  system(environment, RbConfig.ruby, "-Ispec", "-e", RUNNER, "--",
    "spec/integration/#{file}_spec.rb", "-e", filter, "--format", "json", "--out", result,
    out: File::NULL)
  code = $?.exitstatus
  abort "missing RSpec report: #{file}" unless File.size?(result)
  report = JSON.parse(File.read(result))
  abort "invalid run: #{file}" unless report.fetch("examples").size == 1 && report.dig("summary", "errors_outside_of_examples_count") == 0
  [code, report["examples"].first]
end

Dir.mktmpdir("history-mutations") do |directory|
  FileUtils.cp_r("lib", directory)
  MUTATIONS.each do |name, path, original, replacement, file, filter|
    target = File.join(directory, "lib/active_version/#{path}.rb")
    body = File.read(target)
    abort "stale mutation: #{name}" unless body.split(original, -1).size == 2

    code, control = run_example(directory, file, filter)
    abort "control failed: #{name}" unless code.zero? && control["status"] == "passed"

    File.write(target, body.sub(original, replacement))
    code, mutant = run_example(directory, file, filter)
    File.write(target, body)
    abort "survived: #{name}" if code.zero?
    unless code == 1 && mutant["id"] == control["id"] && mutant.dig("exception", "class") == "RSpec::Expectations::ExpectationNotMetError"
      abort "unexpected failure: #{name} #{mutant.dig("exception", "class")}"
    end
    puts "detected #{name}"
  end
end
