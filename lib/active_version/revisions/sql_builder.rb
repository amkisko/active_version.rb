# frozen_string_literal: true

module ActiveVersion
  module Revisions
    # SQL builder for batch revision operations
    module SQLBuilder
      extend ActiveSupport::Concern

      Capture = Struct.new(:transaction, :executing, :values, :versions) do
        def append(current, identity, version, attributes)
          identity = identity.deep_dup
          attributes = attributes.deep_dup
          versions[identity] = version
          values << attributes
          return if current.equal?(transaction)

          # A savepoint may roll back after an inner batch returned.
          current.after_rollback do
            attributes.clear
            versions[identity] = [versions.fetch(identity), version - 1].min
          end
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

        # Generate SQL for batch insert of revisions
        # @param records [Array] Array of ActiveRecord instances
        # @param options [Hash] Options for batch generation
        # @option options [Integer] :version Version number to use
        # @option options [Boolean] :combine (true) Combine into single INSERT statement
        # @option options [Boolean] :force (false) Include non-dirty records
        # @option options [Boolean] :allow_saved (false) Alias for force semantics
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

        def batch_upsert_sql(records, options = {})
          batch_insert_sql(records, options.merge(upsert: true))
        end

        private

        def batch_statements(records, options, execute:, &block)
          records, options = nil, records if records.is_a?(Hash) && options.empty?
          records = Array(records).flatten.compact
          rows = []
          if block && records.empty?
            rows = capture_revision_values(records, execute, &block)
            records = records.flatten.compact
          end

          column = revision_column_for(:version).to_s
          timestamp = Time.current
          sources = []
          records.each do |record|
            destination = record.class.revision_class
            next unless destination
            raise ConfigurationError, "All records must use the batch revision class" unless destination == self
            next unless record.changed? || options[:force] || options[:allow_saved]

            sources << record if execute
            attrs = record.active_version_revision_identity_map
            record.revision_payload_columns.each { |key| attrs[key] = record[key] if record.has_attribute?(key) }
            attrs[column] = options[:version] || 1
            attrs["created_at"] = attrs["updated_at"] = timestamp
            rows << attrs
          end
          ActiveVersion::Identity.lock_sources(sources, audit: false) if sources.any?
          return [] if rows.empty?

          target = Array(source_foreign_key) + [column]
          groups = if options[:combine] == false
            rows.zip
          elsif options[:upsert]
            # An absent field must not turn into a NULL assignment on conflict.
            rows.chunk { |row| row.keys }.map(&:last)
          else
            [rows]
          end
          groups.map do |group|
            HistorySQL.insert(self, group, conflict_target: options[:upsert] ? target : nil)
          end
        end

        def capture_revision_values(records, execute, &block)
          captures = ActiveVersion.store_get(:active_version_revision_batch_state) || {}
          parent = captures[self]
          parent = nil unless execute && parent&.executing
          capture = parent || Capture.new(current_transaction, execute, [], {})
          ActiveVersion.store_set(:active_version_revision_batch_state, captures.merge(self => capture))
          (block.arity == 1) ? yield(BatchCollector.new(records)) : yield
          parent ? [] : capture.values.reject(&:empty?)
        ensure
          ActiveVersion.store_set(:active_version_revision_batch_state, captures.presence)
        end
      end
    end
  end
end
