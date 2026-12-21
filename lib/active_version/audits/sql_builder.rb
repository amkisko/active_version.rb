# frozen_string_literal: true

module ActiveVersion
  module Audits
    # SQL builder for batch audit operations
    module SQLBuilder
      extend ActiveSupport::Concern

      Capture = Struct.new(:transaction, :events, :context, :executing) do
        def append(current, group, identity, values)
          # The caller can still edit nested values before the outer batch flushes.
          event = [group, identity.deep_dup, values.deep_dup]
          events << event
          # A savepoint may roll back after a nested batch has returned.
          current.after_rollback { event.clear } unless current.equal?(transaction)
        end
      end
      private_constant :Capture

      module ClassMethods
        BatchCollector = Struct.new(:records) do
          def <<(record)
            records << record
            self
          end

          def add(record)
            self << record
          end

          def concat(list)
            records.concat(Array(list))
            self
          end

          def to_a
            records
          end
        end

        # Generate SQL for batch insert of audits
        # @param records [Array] Array of ActiveRecord instances to audit
        # @param options [Hash] Options for batch generation
        # @option options [Boolean] :combine (true) Combine into single INSERT statement
        # @option options [Hash] :context Additional context to merge with each audit
        # @return [String] SQL statement(s) for batch insert
        def batch_insert_sql(records = nil, options = {}, &block)
          batch_statements(records, options, execute: false, &block).join(";\n")
        end

        def batch_insert(records = nil, options = {}, &block)
          transaction(requires_new: true) do
            statements = batch_statements(records, options, execute: true, &block)
            next 0 if statements.empty?

            if statements.size > 1 && connection.adapter_name == "PostgreSQL"
              connection.execute(statements.join(";\n"))
            else
              statements.reduce(nil) { |_, sql| connection.execute(sql) }
            end
          end
        end

        private

        def batch_statements(records, options, execute:, &block)
          records, options = normalize_batch_arguments(records, options)
          captures = ActiveVersion.store_get(:active_version_audit_batch_state) || {}
          parent = captures[self]
          parent = nil unless execute && parent&.executing
          groups = {}
          if block&.arity == 0 && Array(records).flatten.compact.empty?
            rows = capture_audit_values(options, groups, captures, parent, execute, &block)
          else
            records = resolve_batch_records(records, &block)
            options = options.merge(context: options[:context].stringify_keys) if options[:context]
            timestamp = Time.current
            sources = []
            rows = records.filter_map do |record|
              destination = record.class.audit_class
              next unless destination
              raise ConfigurationError, "All records must use the batch audit class" unless destination == self

              values = build_batch_audit_values(record, options, groups, parent, timestamp)
              sources << record if execute && values
              values
            end
            ActiveVersion::Identity.lock_sources(sources) if sources.any?
          end
          return [] if parent || rows.empty?

          uncached { assign_batch_versions(groups) }
          batches = (options[:combine] == false) ? rows.zip : [rows]
          batches.map { |batch| HistorySQL.insert_audits(self, batch) }
        end

        def normalize_batch_arguments(records, options)
          if records.is_a?(Hash) && options.empty?
            [nil, records]
          else
            [records, options]
          end
        end

        def resolve_batch_records(records, &block)
          return Array(records).flatten.compact unless block_given?

          collected = []
          if block.arity == 1
            yield(BatchCollector.new(collected))
          else
            yield
          end

          Array(collected).flatten.compact
        end

        def capture_audit_values(options, groups, captures, parent, execute)
          context = options[:context].is_a?(Hash) ? options[:context].stringify_keys : {}
          capture = Capture.new(parent&.transaction || current_transaction, parent&.events || [], context, execute)
          ActiveVersion.store_set(:active_version_audit_batch_state, captures.merge(self => capture))
          yield
          return if parent

          capture.events.filter_map do |group, identity, values|
            next unless values

            identities = groups[group] ||= {}
            (identities[identity] ||= []) << values
            values
          end
        ensure
          ActiveVersion.store_set(:active_version_audit_batch_state, captures.presence)
        end

        def build_batch_audit_values(record, options, version_groups, parent, timestamp)
          # Allow building values even if record hasn't changed (for testing/documentation)
          return nil unless record.changed? || options[:force] || options[:allow_saved]

          # Determine action
          action = if record.new_record?
            "create"
          elsif options[:destroy]
            "destroy"
          else
            "update"
          end

          attrs = {action: action}
          changes_column = ActiveVersion.column_mapper.column_for(record.class, :audits, :changes)
          changes_column = changes_column.name if changes_column.is_a?(Symbol)
          if column_names.include?(changes_column)
            payload = (action == "update") ? :audited_changes : :audited_attributes
            attrs[changes_column] = record.send(payload)
          else
            attrs.merge!(record.send(:audited_attributes).slice(*column_names))
          end
          if record.respond_to?(:audit_comment) && record.audit_comment.present?
            comment_column = audit_column_for(:comment)
            attrs[comment_column] = record.audit_comment if columns_hash.key?(comment_column.to_s)
          end

          # Merge context
          context = ActiveVersion::Audits.context
          instance_context = record.audit_context if record.respond_to?(:audit_context)
          context.merge!(instance_context.stringify_keys) if instance_context.is_a?(Hash)
          context.merge!(options[:context]) if options[:context]
          context_column = audit_column_for(:context)
          attrs[context_column] = context if context.any? && columns_hash.key?(context_column.to_s)

          # Set polymorphic association
          auditable_column = ActiveVersion.column_mapper.column_for(record.class, :audits, :auditable)
          type_column = "#{auditable_column}_type"
          identity_map = if record.respond_to?(:active_version_audit_identity_map)
            record.active_version_audit_identity_map
          elsif record.respond_to?(:active_version_auditable_id_value)
            {"#{auditable_column}_id" => record.active_version_auditable_id_value}
          else
            {"#{auditable_column}_id" => record.id}
          end
          return nil if identity_map.value?(nil)
          attrs.merge!(identity_map)
          attrs[type_column] = if record.respond_to?(:active_version_auditable_type)
            record.active_version_auditable_type
          else
            record.class.polymorphic_name
          end

          # Set user if available
          user_column = ActiveVersion.column_mapper.column_for(record.class, :audits, :user)
          if user_column && columns_hash.key?(user_column.to_s) && defined?(ActiveVersion::RequestStore) && ActiveVersion::RequestStore.audited_user
            user = ActiveVersion::RequestStore.audited_user
            if user.respond_to?(:id)
              attrs[user_column] = user.id
              if user_column.to_s.end_with?("_id") && user.respond_to?(:class)
                type_column_name = user_column.to_s.delete_suffix("_id") + "_type"
                attrs[type_column_name] = user.class.name if columns_hash.key?(type_column_name)
              end
            end
            # If user doesn't have id method, skip setting user column
          end

          record.send(:add_audit_metadata, attrs, timestamp)

          version_column = ActiveVersion.column_mapper.column_for(record.class, :audits, :version)
          group = [type_column, attrs[type_column], version_column]
          if parent
            parent.append(current_transaction, group, identity_map, attrs)
          else
            identities = version_groups[group] ||= {}
            (identities[identity_map] ||= []) << attrs
          end

          attrs
        end

        def assign_batch_versions(groups)
          groups.each do |(type_column, type, version_column), identities|
            scope = where(type_column => type)
            column = identities.keys.first.keys.first
            # Only group integer keys, where Ruby equality matches database equality.
            grouped = type_for_attribute(column).type == :integer &&
              identities.all? { |key, _| key.size == 1 && key[column].is_a?(Integer) }

            identities.each_slice(VERSION_PAGE_SIZE) do |slice|
              if grouped
                ids = slice.map { |key, _| key[column] }
                maxima = scope.where(column => ids).group(column).maximum(version_column)
              end
              slice.each do |key, rows|
                version = (grouped ? maxima[key[column]] : scope.where(key).maximum(version_column)).to_i
                rows.each do |row|
                  version += 1
                  row[version_column] = version
                end
              end
            end
          end
        end
      end
    end
  end
end
