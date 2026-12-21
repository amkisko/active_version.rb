# frozen_string_literal: true

module ActiveVersion
  module HistorySQL
    def self.insert_audits(model, rows)
      payloads = [model.audit_column_for(:changes), model.audit_column_for(:context)].compact.map(&:to_s)
      rows.each do |attributes|
        attributes.stringify_keys!
        payloads.each do |column|
          next unless attributes.key?(column)

          attributes[column] = model.serialize_audit_payload(attributes[column], column_name: column)
        end
      end
      insert(model, rows)
    end

    # Raw INSERTs bypass model assignment. Apply the destination's attribute types
    # before quoting, including custom serializers and encrypted attributes.
    def self.insert(model, rows, conflict_target: nil)
      adapter = model.connection
      table = adapter.quote_table_name(model.table_name)
      columns = rows.each_with_object({}) { |row, keys| keys.merge!(row) }.keys
      names = columns.map { |column| adapter.quote_column_name(column) }.join(", ")
      types = columns.index_with { |column| model.type_for_attribute(column) }
      # Share quotes only for repeated built-in timestamps, never across column codecs.
      times = {}
      tuples = rows.map do |row|
        columns.map do |column|
          type = types[column]
          value = row[column]
          if (column == "created_at" || column == "updated_at") && type.instance_of?(ActiveRecord::Type::DateTime)
            cache = times[column] ||= {}.compare_by_identity
            cache[value] ||= adapter.quote(type.serialize(type.cast(value)))
          else
            adapter.quote(type.serialize(type.cast(value)))
          end
        end.join(", ")
      end.join("), (")

      sql = "INSERT INTO #{table} (#{names}) VALUES (#{tuples})"
      conflict_target ? sql + conflict_clause(adapter, columns, conflict_target) : sql
    end

    def self.conflict_clause(adapter, columns, conflict_target)
      keys = conflict_target.map(&:to_s)
      target = keys.map { |key| adapter.quote_column_name(key) }.join(", ")
      updates = (columns - keys - ["id", "created_at"]).map do |column|
        name = adapter.quote_column_name(column)
        "#{name} = EXCLUDED.#{name}"
      end
      " ON CONFLICT (#{target}) DO UPDATE SET #{updates.join(", ")}"
    end
    private_class_method :conflict_clause
  end
end
