module ActiveVersion
  module Identity
    # Destination models can load before the source declares the actual foreign key.
    module SlotValidation
      private

      def validate_history_slot(column)
        scope = Array(source_foreign_key)
        signature = [column, scope]
        registrations = @history_validations ||= {}
        registrations[:current] = signature
        return if registrations.key?(signature)

        validates column, presence: true, uniqueness: {scope: scope},
          if: -> { registrations[:current] == signature }
        registrations[signature] = true
      end
    end

    def self.source_columns(model, resolver)
      return [] if !resolver || resolver.is_a?(Proc)

      (Array(resolver).map(&:to_s) & model.column_names) - Array(model.primary_key)
    end

    def self.check_key!(record)
      raise ActiveRecord::StaleObjectError.new(record, "update") unless record.id == record.id_in_database
    end

    # Verify every copy against the same locked row, including duplicate batch inputs.
    def self.lock_sources(records, audit: true)
      records.select(&:persisted?).group_by(&:class).sort_by { |model, _| model.table_name }.each do |model, sources|
        key = model.primary_key
        next unless key

        sources.each { |record| check_key!(record) }
        resolver = audit ? model.audited_options[:identity_resolver] : model.revision_identity_resolver
        fields = source_columns(model, resolver)
        next if fields.empty? && !(audit && model.connection.adapter_name == "PostgreSQL")

        lock_source_pages(model, key, fields, sources.group_by(&:id_in_database))
      end
    end

    def self.lock_source_pages(model, key, fields, copies)
      keys = Array(key)
      copies.keys.sort.each_slice(Audits::VERSION_PAGE_SIZE) do |page|
        scope = model.where(key => page).reorder(*keys).lock("FOR NO KEY UPDATE")
        rows = model.uncached { scope.pluck(*keys, *fields) }
        raise ActiveRecord::RecordNotFound, "Could not lock every history source" unless rows.size == page.size
        next if fields.empty?

        rows.each do |row|
          id = key.is_a?(Array) ? row.first(keys.size) : row.first
          copies.fetch(id).each do |record|
            next if fields.each_index.all? { |i| record[fields[i]] == row[keys.size + i] }

            raise ActiveRecord::StaleObjectError.new(record, "update")
          end
        end
      end
    end
    private_class_method :lock_source_pages

    # Active Record turns collections into predicates and an empty hash into no restriction.
    def self.map(columns, values)
      return if columns.empty?

      result = case values
      when Hash
        values.transform_keys(&:to_s).slice(*columns)
      when Array
        columns.zip(values).to_h if values.size == columns.size
      else
        {columns.first => values} if columns.one?
      end
      return unless result && result.size == columns.size
      return if result.any? { |_, value| value.is_a?(Enumerable) }

      result
    end

    def self.resolve(columns, values)
      map(columns, values) || raise(ConfigurationError, "Expected one identity value per column")
    end
  end
end
