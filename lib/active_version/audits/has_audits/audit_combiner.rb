module ActiveVersion
  module Audits
    module HasAudits
      # Methods for combining audits
      module AuditCombiner
        extend ActiveSupport::Concern

        private

        def combine_audits_if_needed
          max_audits = evaluate_max_audits
          return unless max_audits && max_audits > 0
          klass = self.class.audit_class
          changes = klass.audit_column_for(:changes)
          return unless klass.column_names.include?(changes.to_s)

          identity = active_version_audit_identity_map
          return if identity.value?(nil)

          scope = klass.where(identity.merge("#{klass.audit_column_for(:auditable)}_type" => active_version_auditable_type))
          version = klass.audit_column_for(:version)
          ordered = scope.reorder(version => :desc)
          rows = if comparable_audit_json?(klass, changes)
            active = if klass.native_json_payload_column?(changes)
              column = klass.connection.quote_column_name(changes)
              ordered.where("CAST(#{column} AS TEXT) <> ?", "{}")
            else
              ordered.where.not(changes => ["", "{}"])
            end
            active.offset(max_audits - 1).to_a
          else
            # Randomized encodings have no stable empty marker. Decode before
            # counting retained events, even when that requires a full scan.
            ordered.to_a.reject { |row| row.audited_changes == {} }.drop(max_audits - 1)
          end
          combine_audits(scope, rows.reverse!, changes, version)
        end

        def comparable_audit_json?(klass, changes)
          return false unless klass.serializer_for_column(changes).instance_of?(AuditRecord::Serializers::Json)

          type = klass.type_for_attribute(changes.to_s)
          return true if type.instance_of?(ActiveRecord::Type::Text) || type.instance_of?(ActiveRecord::Type::String)
          return true if type.instance_of?(ActiveRecord::Type::Json)

          defined?(ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Jsonb) &&
            type.instance_of?(ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Jsonb)
        end

        def evaluate_max_audits
          max_audits = case (option = audited_options[:max_audits])
          when Proc then option.call
          when Symbol
            # Try instance method first, then class method
            if respond_to?(option, true)
              send(option)
            elsif self.class.respond_to?(option, true)
              self.class.send(option)
            end
          else
            option
          end

          max_audits ||= ActiveVersion.config.max_audits
          Integer(max_audits).abs if max_audits
        end

        def combine_audits(scope, rows, changes, version)
          return unless rows.size > 1

          klass = scope.klass
          target = rows.last
          action = klass.audit_column_for(:action)
          context = klass.audit_column_for(:context)
          has_context = klass.column_names.include?(context.to_s)
          attributes = {}
          metadata = {}
          rows.each do |row|
            payload = row.audited_changes
            # Never clear a row we cannot reconstruct.
            return false unless payload.is_a?(Hash) && payload.any?
            if has_context && !row[context].nil?
              details = row.audited_context
              return false unless details.is_a?(Hash)
              metadata.merge!(details)
            end

            if target[action] == "update" && row[action] != "update"
              # A snapshot value can itself be a two-element array.
              payload = payload.transform_values { |value| [nil, value] }
            elsif target[action] != "update" && row[action] == "update"
              payload = row.new_attributes
            end
            attributes.merge!(payload)
          end

          options = audited_options
          attributes = filter_audit_columns(attributes, options)
          attributes = redact_values(attributes, options, pairs: target[action] == "update")
          return if attributes.empty?

          updates = {changes => klass.serialize_audit_payload(attributes, column_name: changes)}
          updates[context] = klass.serialize_audit_payload(metadata, column_name: context) if metadata.any?

          marker = {changes => klass.serialize_audit_payload({}, column_name: changes)}
          comment = klass.audit_column_for(:comment)
          if klass.column_names.include?(comment.to_s)
            marker[comment] = "[COMBINED] This audit was merged into version #{target[version]}"
          end
          versions = rows.pluck(version)
          versions.pop
          # A caller can keep the inserted audit when compaction errors are logged or silenced.
          klass.transaction(requires_new: true) do
            updated = scope.where(version => target[version]).update_all(updates)
            raise ActiveRecord::StaleObjectError.new(target, "combine") unless updated == 1

            marked = scope.where(version => versions).update_all(marker)
            raise ActiveRecord::StaleObjectError.new(target, "combine") unless marked == versions.size
          end
        end
      end
    end
  end
end
