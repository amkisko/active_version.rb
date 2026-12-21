module ActiveVersion
  module Database
    module Triggers
      # PostgreSQL trigger support for ActiveVersion
      module PostgreSQL
        class << self
          # Generate trigger function for audits
          # @param table_name [String] Name of the table to create trigger for
          # @param audit_table_name [String] Name of the audit table
          # @param options [Hash] Trigger options
          # @return [String] SQL for trigger function
          def generate_audit_trigger_function(table_name, audit_table_name, options = {})
            function_name = quote_identifier("active_version_audit_#{table_name.tr(".", "_")}")
            auditable_type = (options[:auditable_type] || table_name.classify).gsub("'", "''")
            version_column = quote_identifier(options[:version_column] || "version")
            changes_column = quote_identifier(options[:changes_column] || "audited_changes")
            context_column = quote_identifier(options[:context_column] || "audited_context")
            action_column = quote_identifier(options[:action_column] || "action")

            audit_table_name = quote_table(audit_table_name)

            <<~SQL
              CREATE OR REPLACE FUNCTION #{function_name}()
              RETURNS TRIGGER AS $$
              DECLARE
                new_version INTEGER;
                changes JSONB;
                previous_row JSONB;
                current_row JSONB;
                context_data JSONB;
                action_type TEXT;
              BEGIN
                -- Determine action
                IF TG_OP = 'INSERT' THEN
                  action_type := 'create';
                  changes := to_jsonb(NEW.*);
                ELSIF TG_OP = 'UPDATE' THEN
                  action_type := 'update';
                  previous_row := to_jsonb(OLD.*);
                  current_row := to_jsonb(NEW.*);
                  IF previous_row = current_row THEN
                    RETURN NEW;
                  END IF;
                  SELECT COALESCE(jsonb_object_agg(item.key, jsonb_build_array(previous_row -> item.key, item.value)), '{}'::jsonb)
                  INTO changes
                  FROM jsonb_each(current_row) AS item
                  WHERE item.value IS DISTINCT FROM previous_row -> item.key;
                ELSIF TG_OP = 'DELETE' THEN
                  action_type := 'destroy';
                  changes := to_jsonb(OLD.*);
                END IF;

                -- Get version number
                IF action_type = 'create' THEN
                  new_version := 1;
                ELSE
                  SELECT COALESCE(MAX(#{audit_table_name}.#{version_column}), 0) + 1
                  INTO new_version
                  FROM #{audit_table_name}
                  WHERE #{audit_table_name}.auditable_id = COALESCE(NEW.id, OLD.id)
                    AND #{audit_table_name}.auditable_type = '#{auditable_type}';
                END IF;

                -- Get context from session variables (if set)
                context_data := COALESCE(
                  NULLIF(current_setting('active_version.context', true), '')::jsonb,
                  '{}'::jsonb
                );

                -- Insert audit record
                IF TG_OP = 'DELETE' THEN
                  INSERT INTO #{audit_table_name} (
                    auditable_id,
                    auditable_type,
                    #{action_column},
                    #{changes_column},
                    #{version_column},
                    #{context_column},
                    created_at,
                    updated_at
                  ) VALUES (
                    OLD.id,
                    '#{auditable_type}',
                    action_type,
                    changes,
                    new_version,
                    context_data,
                    NOW(),
                    NOW()
                  );
                  RETURN OLD;
                ELSE
                  INSERT INTO #{audit_table_name} (
                    auditable_id,
                    auditable_type,
                    #{action_column},
                    #{changes_column},
                    #{version_column},
                    #{context_column},
                    created_at,
                    updated_at
                  ) VALUES (
                    NEW.id,
                    '#{auditable_type}',
                    action_type,
                    changes,
                    new_version,
                    context_data,
                    NOW(),
                    NOW()
                  );
                  RETURN NEW;
                END IF;
              END;
              $$ LANGUAGE plpgsql;
            SQL
          end

          # Generate trigger for audits
          # @param table_name [String] Name of the table
          # @param options [Hash] Trigger options
          # @return [String] SQL for CREATE TRIGGER statement
          def generate_audit_trigger(table_name, options = {})
            function_name = quote_identifier("active_version_audit_#{table_name.tr(".", "_")}")
            trigger_name = quote_identifier(options[:trigger_name] || "active_version_audit_on_#{table_name.tr(".", "_")}")
            events = options[:events] || [:insert, :update, :delete]

            event_names = events.map { |event| event.to_s.upcase }
            unless event_names.any? && (event_names - %w[INSERT UPDATE DELETE]).empty?
              raise ArgumentError, "audit trigger events must be insert, update, or delete"
            end
            event_clause = event_names.join(" OR ")

            <<~SQL
              CREATE TRIGGER #{trigger_name}
              AFTER #{event_clause} ON #{quote_table(table_name)}
              FOR EACH ROW
              WHEN (coalesce(current_setting('active_version.disabled', true), '') <> 'on')
              EXECUTE FUNCTION #{function_name}();
            SQL
          end

          # Generate trigger function for revisions
          # @param table_name [String] Name of the table
          # @param revision_table_name [String] Name of the revision table
          # @param options [Hash] Trigger options
          # @return [String] SQL for trigger function
          def generate_revision_trigger_function(table_name, revision_table_name, options = {})
            function_name = quote_identifier("active_version_revision_#{table_name.tr(".", "_")}")
            key = options[:foreign_key] || "#{table_name.split(".").last.singularize}_id"
            version = options[:version_column] || "version"
            columns = Array(options[:columns]).map(&:to_s).uniq - [key.to_s, version.to_s, "id", "created_at", "updated_at"]
            raise ArgumentError, "revision trigger generation requires :columns option with payload fields" if columns.empty?

            columns.map! { |name| quote_identifier(name) }
            foreign_key = quote_identifier(key)
            version_column = quote_identifier(version)
            revision_table_name = quote_table(revision_table_name)

            <<~SQL
              CREATE OR REPLACE FUNCTION #{function_name}()
              RETURNS TRIGGER AS $$
              DECLARE
                new_version INTEGER;
              BEGIN
                -- Only create revision on UPDATE
                IF TG_OP != 'UPDATE' THEN
                  RETURN NEW;
                END IF;

                -- Row text supports json columns and distinguishes SQL NULL from JSON null.
                IF NEW::text IS NOT DISTINCT FROM OLD::text THEN
                  RETURN NEW;
                END IF;

                -- Get next version number
                SELECT COALESCE(MAX(#{revision_table_name}.#{version_column}), 0) + 1
                INTO new_version
                FROM #{revision_table_name}
                WHERE #{revision_table_name}.#{foreign_key} = NEW.id;

                -- Create revision with OLD values
                INSERT INTO #{revision_table_name} (
                  #{foreign_key},
                  #{version_column},
                  #{columns.join(", ")},
                  created_at,
                  updated_at
                )
                SELECT
                  NEW.id,
                  new_version,
                  #{columns.map { |name| "OLD.#{name}" }.join(", ")},
                  NOW(),
                  NOW();

                RETURN NEW;
              END;
              $$ LANGUAGE plpgsql;
            SQL
          end

          # Generate trigger for revisions
          # @param table_name [String] Name of the table
          # @param options [Hash] Trigger options
          # @return [String] SQL for CREATE TRIGGER statement
          def generate_revision_trigger(table_name, options = {})
            function_name = quote_identifier("active_version_revision_#{table_name.tr(".", "_")}")
            trigger_name = quote_identifier(options[:trigger_name] || "active_version_revision_on_#{table_name.tr(".", "_")}")

            <<~SQL
              CREATE TRIGGER #{trigger_name}
              AFTER UPDATE ON #{quote_table(table_name)}
              FOR EACH ROW
              WHEN (coalesce(current_setting('active_version.disabled', true), '') <> 'on')
              EXECUTE FUNCTION #{function_name}();
            SQL
          end

          # Drop trigger function
          # @param function_name [String] Name of the function
          # @return [String] SQL for DROP FUNCTION statement
          def drop_trigger_function(function_name)
            "DROP FUNCTION IF EXISTS #{quote_identifier(function_name)}() CASCADE;"
          end

          # Drop trigger
          # @param trigger_name [String] Name of the trigger
          # @param table_name [String] Name of the table
          # @return [String] SQL for DROP TRIGGER statement
          def drop_trigger(trigger_name, table_name)
            "DROP TRIGGER IF EXISTS #{quote_identifier(trigger_name)} ON #{quote_table(table_name)} CASCADE;"
          end

          private

          def quote_identifier(name)
            %("#{name.to_s.gsub('"', '""')}")
          end

          def quote_table(name)
            name.to_s.split(".").map { |part| quote_identifier(part) }.join(".")
          end
        end
      end
    end
  end
end
