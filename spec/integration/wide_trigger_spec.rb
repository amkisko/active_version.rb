require "spec_helper"

RSpec.describe "Wide PostgreSQL audit rows", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  it "preserves sparse, dense, nullable and nested changes and ignores no-ops" do
    skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter?
    connection = Post.connection
    sql = ActiveVersion::Database::Triggers::PostgreSQL
    connection.transaction(requires_new: true) do
      fields = Array.new(128) { |index| "field_#{index}" }
      columns = fields.map { |key| "#{key} text" }.join(", ")
      connection.execute("CREATE TEMP TABLE wide_records (id bigint PRIMARY KEY, payload jsonb, #{columns})")
      connection.execute(<<~SQL)
        CREATE TEMP TABLE wide_audits (
          auditable_id bigint, auditable_type text, action text, audited_changes jsonb,
          version integer, audited_context jsonb, created_at timestamp, updated_at timestamp,
          UNIQUE (auditable_type, auditable_id, version)
        )
      SQL
      connection.execute(sql.generate_audit_trigger_function("wide_records", "wide_audits"))
      connection.execute(sql.generate_audit_trigger("wide_records"))
      connection.execute("INSERT INTO wide_records (id) VALUES (1)")
      connection.execute("UPDATE wide_records SET payload = payload")
      connection.execute(%q(UPDATE wide_records SET field_127 = 'last', payload = '{"values":[null,1]}'))
      connection.execute("UPDATE wide_records SET " + fields.map { |key| "#{key} = '#{key}'" }.join(", "))
      connection.execute("UPDATE wide_records SET field_0 = NULL, payload = NULL")
      events = connection.select_rows("SELECT version, audited_changes FROM wide_audits ORDER BY version")
      expect(events.map(&:first)).to eq([1, 2, 3, 4])
      nested = {"values" => [nil, 1]}
      expect(events.drop(1).map { |_, changes| JSON.parse(changes) }).to eq([
        {"field_127" => [nil, "last"], "payload" => [nil, nested]},
        fields.to_h { |key| [key, [(key == "field_127") ? "last" : nil, key]] },
        {"field_0" => ["field_0", nil], "payload" => [nested, nil]}
      ])
      raise ActiveRecord::Rollback
    end
  end
end
