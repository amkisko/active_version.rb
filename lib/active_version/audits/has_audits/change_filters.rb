# frozen_string_literal: true

module ActiveVersion
  module Audits
    module HasAudits
      # Methods for filtering and processing changes
      module ChangeFilters
        extend ActiveSupport::Concern

        private

        def audited_changes(for_touch: false, exclude_readonly_attrs: false, lock_source: false)
          all_changes = if (for_touch || persisted?) && respond_to?(:changes_to_save)
            changes_to_save
          else
            changes
          end

          all_changes = all_changes.except(*self.class.readonly_attributes.to_a) if exclude_readonly_attrs && !self.class.readonly_attributes.empty?

          options = audited_options
          filtered_changes = filter_audit_columns(all_changes, options)

          reconcile_audit_changes(filtered_changes, options) if lock_source

          # Normalize, redact, and filter
          filtered_changes = normalize_enum_changes(filtered_changes)
          redact_values(filtered_changes, options, pairs: true).to_hash
        end

        def reconcile_audit_changes(changes, options)
          # Full writes can overwrite a peer's changes even when this object is clean.
          columns = changes.keys
          unless partial_updates?
            columns |= attributes_for_update(attribute_names) - non_audited_columns(options)
          end
          return if columns.empty? && audit_comment.blank?

          stored = history_before_write(options[:identity_resolver]) { audit_update_columns(columns, options) }
          return unless stored

          columns.each do |name|
            next unless stored.key?(name)

            pair = changes[name] ||= [nil, self[name]]
            pair[0] = stored[name]
            changes.delete(name) if pair.first == pair.last
          end
        end

        def audit_update_columns(columns, options)
          columns = include_audit_parent_keys(columns, options)
          if options[:storage].to_sym == :mirror_columns
            columns |= (audit_class.column_names & self.class.column_names) - non_audited_columns(options)
          end
          revisions = self.class.revision_options if self.class.respond_to?(:revision_options)
          return columns unless revisions && revisions[:auto] && revisions[:on].include?(:update)
          # A conditional callback decides later. Do not fetch its payload speculatively.
          return columns if revisions[:if] || revisions[:unless] || !self.class.class_revision_enabled?

          columns | revision_payload_columns
        end

        def include_audit_parent_keys(columns, options)
          name = options[:associated_with]
          reflection = audit_parent_reflection(name) if name
          return columns unless reflection

          columns | [reflection.foreign_key, reflection.foreign_type].compact
        end

        def audited_attributes(destroying: false)
          options = audited_options
          attrs = filter_audit_columns(attributes, options)
          if destroying
            previous = history_before_write(options[:identity_resolver]) do
              include_audit_parent_keys(self.class.column_names - non_audited_columns(options), options)
            end
            attrs.merge!(previous ? filter_audit_columns(previous, options) : attributes_in_database.slice(*attrs.keys))
          end
          redact_values(normalize_enum_changes(attrs), options, pairs: false)
        end

        def filter_audit_columns(values, options)
          return values.slice(*options[:only]).except(*options[:except]) if options[:only].present?

          values.except(*non_audited_columns(options))
        end

        def non_audited_columns(options = audited_options)
          ignored = [*self.class.primary_key, self.class.inheritance_column, *ActiveVersion.config.ignored_attributes.map(&:to_s)]
          ignored = (self.class.column_names | ignored) - options[:only] if options[:only].present?
          options[:except].empty? ? ignored : ignored | options[:except]
        end

        def normalize_enum_changes(changes)
          return changes if ActiveVersion.config.store_synthesized_enums

          self.class.defined_enums.each do |name, values|
            next unless changes.has_key?(name)

            changes[name] = if changes[name].is_a?(Array)
              changes[name].map { |v| values[v] }
            else
              values[changes[name]]
            end
          end
          changes
        end

        def redact_values(values, options, pairs:)
          filter_attr_values(
            audited_changes: values, attrs: options[:redacted],
            placeholder: options[:redaction_value] || REDACTED, pairs: pairs
          )
          return values unless respond_to?(:encrypted_attributes) && encrypted_attributes.present?

          filter_attr_values(
            audited_changes: values, attrs: Array(encrypted_attributes).map(&:to_s), pairs: pairs
          )
        end

        def filter_attr_values(audited_changes: {}, attrs: [], placeholder: "[FILTERED]", pairs: false)
          attrs.each do |attr|
            next unless audited_changes.key?(attr)

            # A snapshot must not reveal collection length through the number of masks.
            audited_changes[attr] = pairs ? [placeholder, placeholder] : placeholder
          end
          audited_changes
        end
      end
    end
  end
end
