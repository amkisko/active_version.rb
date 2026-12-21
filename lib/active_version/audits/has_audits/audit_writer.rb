# frozen_string_literal: true

module ActiveVersion
  module Audits
    module HasAudits
      # Methods for writing audits to the database
      module AuditWriter
        extend ActiveSupport::Concern

        private

        def write_audit(attrs)
          captured_comment = attrs.delete(:comment) || audit_comment
          instance_context = attrs.delete(:context) { audit_context }
          captured_context = ActiveVersion::Audits.context
          captured_context.merge!(instance_context.stringify_keys) if instance_context.is_a?(Hash)

          self.audit_comment = nil
          self.audit_context = nil

          if auditing_enabled
            attrs[:comment] = captured_comment

            run_callbacks(:audit) do
              # Build insert attributes
              changes_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :changes)
              context_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :context)
              auditable_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :auditable)
              version_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :version)
              capture = ActiveVersion.store_get(:active_version_audit_batch_state)&.[](audit_class)

              insert_attrs = {}

              # Map action
              insert_attrs[:action] = attrs[:action]

              # Map audited_changes
              changes_column_exists = audit_class.column_names.include?(changes_column.to_s)
              if changes_column_exists
                insert_attrs[capture ? changes_column : :audited_changes] = attrs[:audited_changes] || attrs[changes_column]
              end

              # For structured table storage, mirror audited fields into dedicated columns.
              if current_audited_options[:storage].to_sym == :mirror_columns
                # Prefer callback-provided payload so update events use explicit old/new
                # pairs (we persist the "new" side for table columns).
                structured_payload = attrs[:audited_changes] || attrs[changes_column]
                # Fallback for create/destroy or custom flows that do not pass payload.
                structured_payload ||= audited_attributes
                map_structured_audit_columns(insert_attrs, structured_payload, update: attrs[:action] == "update")
                copy_shared_source_columns(insert_attrs)
              end

              # Map comment
              if attrs[:comment].present?
                comment_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :comment)
                insert_attrs[comment_column] = attrs[:comment] if audit_class.columns_hash.key?(comment_column.to_s)
              end

              captured_context.merge!(capture.context) if capture
              if captured_context.any? && audit_class.columns_hash.key?(context_column.to_s)
                insert_attrs[capture ? context_column : :audited_context] = captured_context
              end

              # Set polymorphic association
              # In before_update, the record should already have an ID
              # But ensure we have a valid ID before creating the audit
              identity_map = active_version_audit_identity_map
              return nil if identity_map.value?(nil) # Skip until identity is fully available

              insert_attrs.merge!(identity_map)
              # Use class_name from options if provided (for dynamically created classes)
              # Otherwise use the actual class name
              auditable_type = active_version_auditable_type
              if auditable_type.nil?
                raise ConfigurationError, "Cannot determine class name for dynamically created class. Please specify class_name option in has_audits (e.g., has_audits as: PostAudit, class_name: 'Post')"
              end
              auditable_type_column = "#{auditable_column}_type"
              insert_attrs[auditable_type_column] = auditable_type

              # Set user from RequestStore or config
              user_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :user)
              if user_column && audit_class.columns_hash.key?(user_column.to_s) && !insert_attrs.key?(user_column)
                user = ActiveVersion::RequestStore.audited_user if defined?(ActiveVersion::RequestStore)
                user ||= begin
                  user_method = ActiveVersion.config.current_user_method
                  send(user_method) if respond_to?(user_method, true)
                end
                if user
                  insert_attrs[user_column] = user.respond_to?(:id) ? user.id : user
                  if user_column.to_s.end_with?("_id") && user.respond_to?(:class, true)
                    type_column = user_column.to_s.gsub("_id", "_type")
                    insert_attrs[type_column] = user.class.name if audit_class.column_names.include?(type_column.to_s)
                  end
                end
              end

              # Set request_uuid from RequestStore or generate
              uuid_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :request_uuid)
              if uuid_column && audit_class.column_names.include?(uuid_column.name) && !insert_attrs.key?(uuid_column)
                insert_attrs[uuid_column] = ActiveVersion::RequestStore.request_uuid if defined?(ActiveVersion::RequestStore)
                insert_attrs[uuid_column] ||= SecureRandom.uuid if insert_attrs[uuid_column].blank?
              end

              # Set remote_address from RequestStore
              address_column = ActiveVersion.column_mapper.column_for(self.class, :audits, :remote_address)
              if address_column && audit_class.column_names.include?(address_column.name) && !insert_attrs.key?(address_column)
                insert_attrs[address_column] = ActiveVersion::RequestStore.remote_address if defined?(ActiveVersion::RequestStore)
              end

              add_audit_metadata(insert_attrs, Time.current)

              if capture
                group = [auditable_type_column, auditable_type, version_column]
                capture.append(self.class.current_transaction, group, identity_map, insert_attrs)
                return nil
              end

              if attrs[:action] == "create"
                insert_attrs[version_column] = 1
              else
                ActiveVersion::Identity.lock_sources([self]) unless @active_version_history_before
                max_version = audit_class.uncached do
                  audit_class.where({auditable_type_column => auditable_type}.merge!(identity_map))
                    .maximum(version_column)
                end
                insert_attrs[version_column] = max_version.to_i + 1
              end

              create_audit_record_with_version_retry!(
                insert_attrs,
                version_column: version_column,
                auditable_column: auditable_column,
                action: attrs[:action]
              )
            end
          end
        end

        def add_audit_metadata(values, timestamp)
          columns = audit_class.columns_hash
          values[:created_at] = timestamp if columns.key?("created_at")
          values[:updated_at] = timestamp if columns.key?("updated_at")

          name = current_audited_options[:associated_with]
          return unless name

          prefix = audit_class.audit_column_for(:associated)&.to_s&.delete_suffix("_id")
          return unless prefix

          id_column = "#{prefix}_id"
          type_column = "#{prefix}_type"
          return unless columns.key?(id_column) && columns.key?(type_column)

          reflection = audit_parent_reflection(name)
          if reflection
            destroying = values[:action] == "destroy"
            id = audit_parent_key(reflection.foreign_key, destroying)
            type = reflection.polymorphic? ? audit_parent_key(reflection.foreign_type, destroying) : reflection.klass.polymorphic_name
          else
            parent = send(name)
            id = parent&.id
            type = parent&.class&.polymorphic_name
          end
          return unless id && type

          values[id_column] = id
          values[type_column] = type
        end

        # A direct belongs_to stores the parent's identity on the source itself.
        def audit_parent_reflection(name)
          reflection = self.class.reflect_on_association(name)
          return unless reflection&.belongs_to? && !reflection.scope && !reflection.options[:primary_key]
          return if reflection.foreign_key.is_a?(Array)

          reflection
        end

        def audit_parent_key(column, destroying)
          stored = @active_version_history_before
          return stored[column] if stored&.key?(column) && (destroying || !has_attribute?(column))
          return attribute_in_database(column) if destroying
          return self[column] unless stored&.key?(column) && partial_updates?

          will_save_change_to_attribute?(column) ? self[column] : stored[column]
        end

        # One retry on unique (version) collision. Each insert uses a savepoint so
        # PostgreSQL can continue the outer update/lock transaction after a unique violation.
        def create_audit_record_with_version_retry!(insert_attrs, version_column:, auditable_column:, action:)
          attempt = 0
          begin
            attempt += 1
            self.class.transaction(requires_new: true) do
              audit_class.create!(insert_attrs)
            end
            combine_audits_if_needed if action != "create"
            association(:audits).reset if association_cached?(:audits)
            nil
          rescue => error
            unless ActiveVersion::UniqueVersionCollision.match?(error, version_column: version_column) &&
                action != "create" && attempt < 2
              handle_audit_errors(error, action)
              return nil
            end

            auditable_type_for_query = active_version_auditable_type
            if auditable_type_for_query.nil?
              raise ConfigurationError, "Cannot determine class name for dynamically created class. Please specify class_name option in has_audits"
            end

            max_version = audit_class.uncached do
              audit_class.where({"#{auditable_column}_type" => auditable_type_for_query}.merge(active_version_audit_identity_map))
                .maximum(version_column) || 0
            end
            insert_attrs[version_column] = max_version + 1
            retry
          end
        end

        def handle_audit_errors(error, action)
          ActiveVersion::Instrumentation.instrument_audit_write_failed(self, error: error, action: action)
          propagate_history_interruption!(error)
          behavior = audited_options[:error_behavior] || ActiveVersion.config.audit_error_behavior || :exception

          case behavior
          when :log
            log_audit_errors(error, action)
          when :exception
            raise error
          when :silent
            # noop
          end
        end

        def log_audit_errors(error, action)
          ActiveVersion.logger&.warn("Unable to create audit for #{action} of #{self.class.name} (#{error.class})")
        end

        def map_structured_audit_columns(insert_attrs, payload, update:)
          return unless payload.is_a?(Hash)

          payload.each do |attr, value|
            column_name = attr.to_s
            next unless audit_class.column_names.include?(column_name)

            insert_attrs[column_name] = (update && value.is_a?(Array)) ? value.last : value
          end
        end

        # Ensure table-storage audits can carry source identity/partition columns
        # even when those attributes did not change in this event.
        def copy_shared_source_columns(insert_attrs)
          shared_columns = audit_class.column_names & self.class.column_names
          excluded = [
            "id", "created_at", "updated_at",
            ActiveVersion.column_mapper.column_for(self.class, :audits, :changes).to_s,
            ActiveVersion.column_mapper.column_for(self.class, :audits, :context).to_s,
            ActiveVersion.column_mapper.column_for(self.class, :audits, :version).to_s,
            ActiveVersion.column_mapper.column_for(self.class, :audits, :action).to_s
          ]
          redacted = Array(audited_options[:redacted]).map(&:to_s)
          encrypted = respond_to?(:encrypted_attributes) ? Array(encrypted_attributes).map(&:to_s) : []
          shared_columns -= (excluded + non_audited_columns + redacted + encrypted)

          shared_columns.each do |column_name|
            next if insert_attrs.key?(column_name)
            if @active_version_history_before&.key?(column_name)
              insert_attrs[column_name] = @active_version_history_before[column_name]
            elsif has_attribute?(column_name)
              insert_attrs[column_name] = self[column_name]
            end
          end
        end
      end
    end
  end
end
