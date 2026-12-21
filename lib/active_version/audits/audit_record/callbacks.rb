module ActiveVersion
  module Audits
    module AuditRecord
      # Callback methods for setting audit attributes
      module Callbacks
        extend ActiveSupport::Concern

        private

        def set_version_number
          auditable_column = nil
          begin
            source_class = self.class.source_class
            version_column = ActiveVersion.column_mapper.column_for(source_class, :audits, :version)
            return unless self[version_column].nil?
            auditable_column = ActiveVersion.column_mapper.column_for(source_class, :audits, :auditable)
          rescue NameError
            version_column = ActiveVersion.config.audit_version_column
            return unless self[version_column].nil?
            auditable_column = ActiveVersion.config.audit_auditable_column
          end

          type_column = auditable_column.to_s.end_with?("_type") ? auditable_column.to_s : "#{auditable_column}_type"
          identity_columns = source_identity_columns(auditable_column)

          if action == "create"
            self[version_column] = 1
          else
            auditable_type_value = self[type_column]
            return if auditable_type_value.nil? || identity_columns.any? { |column| self[column].nil? }

            scope = self.class.where(type_column => auditable_type_value)
            identity_columns.each do |column|
              scope = scope.where(column => self[column])
            end
            max_version = scope.maximum(version_column).to_i
            self[version_column] = max_version + 1
          end
        end

        def set_audit_user
          user_column = begin
            ActiveVersion.column_mapper.column_for(self.class.source_class, :audits, :user)
          rescue NameError
            ActiveVersion.config.audit_user_column
          end
          return unless user_column && self.class.columns_hash.key?(user_column.to_s)

          # Try to get user from RequestStore first (like audited)
          user = ActiveVersion::RequestStore.audited_user if defined?(ActiveVersion::RequestStore)
          user ||= begin
            user_method = ActiveVersion.config.current_user_method
            if respond_to?(user_method, true)
              send(user_method)
            end
          end

          if user
            self[user_column] = user.respond_to?(:id) ? user.id : user
            # Set polymorphic type if user is polymorphic
            if user_column.to_s.end_with?("_id") && user.respond_to?(:class)
              type_column = user_column.to_s.gsub("_id", "_type")
              self[type_column] = user.class.name if self.class.column_names.include?(type_column)
            end
          end
        end

        def set_request_uuid
          uuid_column = begin
            ActiveVersion.column_mapper.column_for(self.class.source_class, :audits, :request_uuid)
          rescue NameError
            ActiveVersion.config.audit_request_uuid_column
          end
          return unless uuid_column && self.class.column_names.include?(uuid_column.to_s)

          # Try RequestStore first, then generate UUID
          self[uuid_column] = ActiveVersion::RequestStore.request_uuid if defined?(ActiveVersion::RequestStore)
          self[uuid_column] ||= SecureRandom.uuid if self[uuid_column].blank?
        end

        def set_remote_address
          address_column = begin
            ActiveVersion.column_mapper.column_for(self.class.source_class, :audits, :remote_address)
          rescue NameError
            ActiveVersion.config.audit_remote_address_column
          end
          return unless address_column && self.class.column_names.include?(address_column.to_s)

          # Try RequestStore first
          if defined?(ActiveVersion::RequestStore)
            self[address_column] = ActiveVersion::RequestStore.remote_address
          end
        end

        def set_audited_context
          context_column = begin
            ActiveVersion.column_mapper.column_for(self.class.source_class, :audits, :context)
          rescue NameError
            ActiveVersion.config.audit_context_column
          end
          return unless context_column && self.class.columns_hash.key?(context_column.to_s)

          # Context should already be set during creation via write_audit
          # This callback ensures it's set if it wasn't set during creation
          return if self[context_column].present?

          context = ActiveVersion::Audits.context
          self.audited_context = context if context.any?
        end

        def instrument_audit_created
          ActiveVersion::Instrumentation.instrument_audit_created(self) { audit_source }
        end

        def audit_source
          source = self.class.source_class
          options = source.audited_options
          return unless options
          column = ActiveVersion.column_mapper.column_for(source, :audits, :auditable)
          return unless self["#{column}_type"] == (options[:class_name] || source.polymorphic_name)

          # A callable identity has no general inverse. Never guess a primary key.
          resolver = options[:identity_resolver] || source.primary_key
          return if resolver.is_a?(Proc)

          keys = Array(resolver).map(&:to_s)
          return unless (keys - source.column_names).empty?

          values = source_identity_columns(column).map { |key| self[key] }
          identity = ActiveVersion::Identity.map(keys, values)
          source.find_by(identity) if identity && !identity.value?(nil)
        rescue NameError, ActiveRecord::RecordNotFound
          nil
        end

        def source_identity_columns(auditable_column)
          configured = if self.class.respond_to?(:source_identity_columns)
            self.class.source_identity_columns
          end
          Array(configured.presence || "#{auditable_column}_id").map(&:to_s)
        end
      end
    end
  end
end
