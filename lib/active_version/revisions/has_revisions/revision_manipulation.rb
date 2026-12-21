# frozen_string_literal: true

module ActiveVersion
  module Revisions
    module HasRevisions
      # Methods for manipulating revisions
      module RevisionManipulation
        extend ActiveSupport::Concern

        # Adjacent moves and savepoint rollbacks share the already selected suffix.
        Cursor = Struct.new(:row, :following) do
          def version = row.first

          def rows
            result = []
            node = self
            while node
              result << node.row
              node = node.following
            end
            result
          end
        end
        private_constant :Cursor

        # Create snapshot for this record
        def create_snapshot!(opts = {})
          if persisted? && !@active_version_history_before
            Identity.check_key!(self)
            if self.class.revision_identity_resolver
              return with_revision_selection { write_snapshot!(opts) }
            end
          end
          write_snapshot!(opts)
        end

        def write_snapshot!(opts)
          timestamp = opts[:timestamp] || Time.current
          only_attrs = opts[:only]
          except_attrs = opts[:except]
          use_old_values = opts.fetch(:use_old_values, false)
          version_column = revision_version_column
          capture = revision_capture
          identity = active_version_revision_identity_map

          # Check debounce time - merge with previous revision if within window
          debounce_time = opts[:debounce_time] || ActiveVersion.config.debounce_time
          if !capture && debounce_time
            last_for_merge = last_revision_for_debounce_merge(debounce_time, timestamp, identity)
            if last_for_merge
              merge_with_previous_revision!(timestamp, only_attrs, except_attrs, use_old_values, last_revision: last_for_merge)
              return last_for_merge.reload
            end
          end

          new_version = (capture&.versions&.[](identity) || stored_revision_version(identity)) + 1

          # Refresh only columns with default functions (query optimization).
          # Never overwrite attributes the caller is about to save.
          refreshable_columns = refreshable_column_names
          if refreshable_columns.any?
            pending_changes = if respond_to?(:changes_to_save) && changes_to_save.present?
              changes_to_save.keys.map(&:to_s)
            elsif respond_to?(:changed)
              Array(changed).map(&:to_s)
            else
              []
            end
            columns_to_refresh = refreshable_columns - pending_changes
            if columns_to_refresh.any?
              refreshed = self.class.select(columns_to_refresh).find(id)
              columns_to_refresh.each do |col|
                refreshed_value = if refreshed.respond_to?(col)
                  refreshed.public_send(col)
                elsif refreshed.respond_to?(:[])
                  refreshed[col]
                end
                self[col] = refreshed_value
              end
            end
          end

          # Capture base values for the snapshot.
          # For before_update callbacks, prefer persisted values to capture old state.
          stored = @active_version_history_before if use_old_values
          if stored && !only_attrs && !except_attrs && revision_payload_columns.all? { |key| stored.key?(key) }
            base_attrs = stored
          else
            base_attrs = snapshot_base_attributes(use_old_values)
            base_attrs.merge!(stored) if stored
          end

          snapshot_attrs = revision_payload(base_attrs, only_attrs, except_attrs, snapshot: true)

          version_column_sym = version_column.is_a?(Symbol) ? version_column : version_column.to_sym

          # Build revision with explicit foreign key to ensure it's set
          revision_attrs = {
            version_column_sym => new_version,
            :created_at => timestamp,
            :updated_at => timestamp
          }
          identity.each { |key, value| revision_attrs[key.to_sym] = value }
          # Merge snapshot attributes (convert all keys to symbols for ActiveRecord)
          snapshot_attrs.each do |k, v|
            key_sym = k.is_a?(Symbol) ? k : k.to_sym
            revision_attrs[key_sym] = v
          end

          if capture
            capture.append(self.class.current_transaction, identity, new_version, revision_attrs.stringify_keys)
            pseudo = self.class.revision_class.new(revision_attrs)
            pseudo.define_singleton_method(:persisted?) { true }
            pseudo
          else
            begin
              revision = create_revision_record_with_version_retry!(revision_attrs, version_column_sym, identity)
            rescue ActiveRecord::RecordInvalid => error
              revision = handle_revision_errors(
                error,
                revision_attrs: revision_attrs,
                version_column_sym: version_column_sym,
                new_version: new_version,
                invalid_record: error.record
              )
              return revision unless revision
            rescue => error
              revision = handle_revision_errors(
                error,
                revision_attrs: revision_attrs,
                version_column_sym: version_column_sym,
                new_version: new_version
              )
              return revision unless revision
            end

            # Force reload association to ensure it's visible
            revisions.reset
            if only_attrs || except_attrs
              excluded_keys = base_attrs.keys - snapshot_attrs.keys
              filtered_keys = revision.attributes.keys - excluded_keys
              revision.instance_variable_set(:@active_version_attributes_filter, filtered_keys)
            end
            revision
          end
        end

        private :write_snapshot!

        # Revert to a specific version (creates new revision)
        def revert_to(version:)
          from_version = current_version
          target_revision_record = revisions_scope.at_version(version).first
          return false unless target_revision_record

          update!(revision_payload(target_revision_record.attributes))
          ActiveVersion::Instrumentation.instrument_revision_reverted(
            self,
            from_version: from_version,
            to_version: version,
            strategy: :revert_to
          )
          true
        end

        def revision_capture
          ActiveVersion.store_get(:active_version_revision_batch_state)&.[](self.class.revision_class)
        end

        def ensure_stored_revisions!
          raise ConfigurationError, "Navigate revisions outside batch capture" if revision_capture
        end
        private :revision_capture, :ensure_stored_revisions!

        def undo!(append: false)
          ensure_stored_revisions!
          with_revision_selection(check_head: !@active_version_pointer) do
            # Keep the live value available for redo, even on the first undo.
            unless @active_version_pointer
              next false unless revisions_scope.exists?
              head = create_snapshot!(use_old_values: false, debounce_time: -1)
              next false unless head
            end
            column = revision_version_column
            position = head ? head[column] : current_version
            previous = revisions_scope.where(column => ...position).order(column => :desc).take
            previous ? restore_revision!(previous, append: append, column: column, step: :undo, from_version: position) : false
          end
        end

        def redo!
          ensure_stored_revisions!
          return false unless @active_version_pointer&.following

          with_revision_selection do
            column = revision_version_column
            following = revisions_scope.find_by(column => @active_version_pointer.following.version)
            following ? restore_revision!(following, append: false, column: column, step: :redo) : false
          end
        end

        def switch_to!(version, append: false)
          ensure_stored_revisions!
          with_revision_selection do
            revision = revisions_scope.find_by(revision_version_column => version)
            revision ? restore_revision!(revision, append: append) : false
          end
        end

        def with_revision_selection(check_head: false, &block)
          return false unless persisted?

          self.class.transaction(requires_new: true) do
            lock_revision_source!(check_head: check_head)
            self.class.revision_class.uncached(&block)
          end
        end
        private :with_revision_selection

        def restore_revision!(revision, append:, column: revision_version_column, step: nil, from_version: current_version)
          version = revision[column]
          attrs = {}
          revision_payload_columns.each do |name|
            attrs[name] = revision[name] if has_attribute?(name) && revision.has_attribute?(name)
          end
          if append && version < from_version
            # The cursor may be behind a still-reachable redo branch.
            identity = active_version_revision_identity_map
            number = stored_revision_version(identity) + 1
            snapshot = attrs.merge(identity).symbolize_keys
            snapshot[column.to_sym] = number
            snapshot[:created_at] = Time.current
            revision = create_revision_record_with_version_retry!(snapshot, column.to_sym, identity)
            version = revision[column]
            step = nil
          end

          cursor = revision_cursor(revision, version, step)
          assign_attributes(attrs)
          self.class.without_revisions { save! }
          move_revision_pointer(cursor)
          ActiveVersion::Instrumentation.instrument_revision_switch_applied(
            self, from_version: from_version, to_version: version, append: append
          )
          true
        end
        private :restore_revision!

        # Get diff from specific time or version
        def diff_from(time: nil, version: nil)
          raise ArgumentError, "Time or version must be specified" if time.nil? && version.nil?

          version_column = revision_version_column
          from_version = if version
            revisions_scope.find_by(version_column => version)
          else
            find_revision_by_time(ActiveVersion.parse_time(time))
          end

          from_version ||= revisions_scope.order(version_column => :asc).first
          return {"id" => id, "changes" => {}} unless from_version

          build_diff(revision_payload(from_version.attributes), revision_payload(attributes))
        end

        def deleted_column?(column)
          !has_attribute?(column.to_s)
        end

        def apply_revision_diff(version, changes)
          changes.each do |k, v|
            column = k.to_s
            next if deleted_column?(column)
            next unless has_attribute?(column)

            self[column] = deserialize_value(column, v)
          end
          self
        end

        def deserialize_value(column, value)
          return value unless has_attribute?(column)
          @attributes[column.to_s].type.deserialize(value)
        rescue
          value  # Fallback to raw value
        end

        def should_merge_with_previous?(debounce_time, timestamp)
          !last_revision_for_debounce_merge(debounce_time, timestamp).nil?
        end

        # Latest revision row if +timestamp+ falls within +debounce_time+ seconds after that revision; one query.
        def last_revision_for_debounce_merge(debounce_time, timestamp, identity = active_version_revision_identity_map)
          return nil unless debounce_time

          version_column = ActiveVersion.column_mapper.column_for(self.class, :revisions, :version)
          last_revision = revisions_scope(identity).order(version_column => :desc).first
          return nil unless last_revision

          time_diff = timestamp.to_f - last_revision.created_at.to_f
          return nil if time_diff > debounce_time

          last_revision
        end

        def merge_with_previous_revision!(timestamp, only_attrs, except_attrs, use_old_values, last_revision: nil)
          version_column = ActiveVersion.column_mapper.column_for(self.class, :revisions, :version)
          last_revision ||= revisions_scope.order(version_column => :desc).first
          return unless last_revision

          # Callback path stores pre-change state. Keep the earliest pre-state and
          # only extend the debounce window; overwriting would drop history (A -> B
          # then B -> C within the window must leave A, not replace it with B).
          if use_old_values
            last_revision.class.where(id: last_revision.id).update_all(updated_at: timestamp)
            revisions.reset
            return
          end

          update_hash = revision_payload(attributes, only_attrs, except_attrs)
          update_hash["updated_at"] = timestamp
          last_revision.class.where(id: last_revision.id).update_all(update_hash)
          revisions.reset
        end

        # One retry on unique (version) collision. Each insert uses a savepoint so
        # PostgreSQL can continue the outer update/lock transaction after a unique violation.
        def create_revision_record_with_version_retry!(revision_attrs, version_column_sym, identity)
          attempt = 0
          begin
            attempt += 1
            self.class.transaction(requires_new: true) do
              revisions.create!(revision_attrs)
            end
          rescue => error
            raise error unless ActiveVersion::UniqueVersionCollision.match?(error, version_column: version_column_sym)
            raise error if attempt >= 2

            max_version = self.class.revision_class.uncached { stored_revision_version(identity) }
            revision_attrs[version_column_sym] = max_version + 1
            retry
          end
        end

        def handle_revision_errors(error, revision_attrs:, version_column_sym:, new_version:, invalid_record: nil)
          ActiveVersion::Instrumentation.instrument_revision_write_failed(self, error: error)
          propagate_history_interruption!(error)
          behavior = self.class.revision_options&.dig(:error_behavior) ||
            ActiveVersion.config.revision_error_behavior ||
            :exception

          case behavior
          when :exception
            raise build_revision_error_message(
              error,
              revision_attrs: revision_attrs,
              version_column_sym: version_column_sym,
              new_version: new_version,
              invalid_record: invalid_record
            )
          when :log
            ActiveVersion.logger&.warn(
              build_revision_error_message(
                error,
                revision_attrs: revision_attrs,
                version_column_sym: version_column_sym,
                new_version: new_version,
                invalid_record: invalid_record
              )
            )
            nil
          when :silent
            nil
          end
        end

        def build_revision_error_message(error, revision_attrs:, version_column_sym:, new_version:, invalid_record: nil)
          message = "Failed to create revision: #{error.class}"
          message += "\nRevision attribute keys: #{revision_attrs.keys.map(&:to_s).sort.join(", ")}"
          message += "\nIdentity keys: #{active_version_revision_identity_map.keys.map(&:to_s).sort.join(", ")}"
          message += "\nVersion column: #{version_column_sym}, New version: #{new_version}"
          if invalid_record
            message += "\nRevision class: #{self.class.revision_class.name}"
            message += "\nSource class: #{self.class.name}"
            message += "\nRecord error fields: #{invalid_record.errors.attribute_names.map(&:to_s).uniq.sort.join(", ")}"
            message += "\nRecord valid?: #{invalid_record.valid?}"
          end
          message
        end
        private :create_revision_record_with_version_retry!, :handle_revision_errors, :build_revision_error_message

        def refreshable_column_names
          @refreshable_column_names ||=
            self.class.columns
              .select(&:default_function)
              .reject { |column| source_primary_key_columns.include?(column.name) }
              .map(&:name)
        end

        def initialize_dup(other)
          @active_version_pointer = @active_version_pointer_history = nil
          super
        end
        private :initialize_dup

        def revision_branch(version, lock: false)
          klass = self.class.revision_class
          key = klass.primary_key
          raise ConfigurationError, "A revision cursor requires a primary key" unless key

          column = revision_version_column
          scope = revisions_scope.where(column => version..).reorder(column => :asc)
          scope = scope.lock if lock
          # Slot numbers can be reused. Retain row keys, not full snapshot payloads.
          klass.uncached { scope.pluck(column, *Array(key), :updated_at) }
        end

        def revision_cursor(revision, version, step)
          row = [version, *revision.id, revision[:updated_at]]
          return Cursor.new(row, @active_version_pointer) if step == :undo && @active_version_pointer

          cursor = if step == :redo
            @active_version_pointer.following
          else
            tail = nil
            revision_branch(version).reverse_each { |item| tail = Cursor.new(item, tail) }
            tail
          end
          raise ActiveRecord::StaleObjectError.new(self, "switch") unless cursor&.row == row

          cursor
        end

        # At READ COMMITTED, select the branch in a fresh statement after waiting.
        def lock_revision_source!(check_head: false)
          Identity.check_key!(self)
          fields = Identity.source_columns(self.class, self.class.revision_identity_resolver)
          return if fields.empty? && self.class.connection.adapter_name != "PostgreSQL"

          source = self.class.where(self.class.primary_key => [id_in_database]).lock("FOR NO KEY UPDATE")
          source = source.where(fields.index_with { |name| self[name] }) if fields.any?
          columns = revision_payload_columns & self.class.column_names if check_head
          if columns&.any?
            # A stale first undo would save the wrong live values for redo.
            expected = columns.map { |name| attribute_in_database(name) }
            expected = expected.first if columns.one?
            return if source.pluck(*columns) == [expected]
          elsif source.exists?
            return
          end
          raise ActiveRecord::StaleObjectError.new(self, "update")
        end
        private :lock_revision_source!

        def truncate_revision_branch!
          lock_revision_source!
          version = @active_version_pointer.version
          selected = @active_version_pointer.rows
          unless revision_branch(version, lock: true) == selected
            raise ActiveRecord::StaleObjectError.new(self, "update")
          end

          delete_redo_rows(selected) if selected.size > 1
          revisions.reset
          move_revision_pointer(nil)
        end

        def delete_redo_rows(selected)
          klass = self.class.revision_class
          key = klass.primary_key
          selected.shift
          ids = selected.map! { |row| key.is_a?(Array) ? row[1...-1] : row[1] }
          # Pass large integer sets as one PostgreSQL array. Keep exact keys even across gaps.
          if ids.size >= 100 && klass.connection.adapter_name == "PostgreSQL" && klass.columns_hash[key]&.type == :integer && ids.all?(Integer)
            column = klass.connection.quote_column_name(key)
            revisions_scope.where("#{column} = ANY (?::bigint[])", "{#{ids.join(",")}}").delete_all
          else
            revisions_scope.where(key => ids).delete_all
          end
        end
        private :revision_branch, :revision_cursor, :truncate_revision_branch!, :delete_redo_rows

        def move_revision_pointer(cursor)
          transaction = self.class.current_transaction
          if transaction.open?
            # Several moves can share a transaction. Only undo the discarded suffix,
            # regardless of the order in which rollback callbacks run.
            history = @active_version_pointer_history ||= []
            offset = history.size
            history << @active_version_pointer
            transaction.after_rollback do
              @active_version_pointer = history.slice!(offset..).first if offset < history.size
            end
            transaction.after_commit { history.clear }
          end
          @active_version_pointer = cursor
        end
        private :move_revision_pointer

        def snapshot_base_attributes(use_old_values)
          attrs = if use_old_values
            if respond_to?(:attributes_in_database)
              # Build a full snapshot: start from current attributes, then
              # overlay persisted ("old") values for changed columns.
              # Using only attributes_in_database would keep only changed keys
              # and can drop required NOT NULL columns on revision rows.
              merged = attributes
              attributes_in_database.each do |key, value|
                merged[key] = value
              end
              merged
            else
              attributes.each_with_object({}) do |(k, v), h|
                h[k] = respond_to?(:attribute_in_database) ? attribute_in_database(k) : v
              end
            end
          else
            attributes
          end

          attrs.except(*source_primary_key_columns, "created_at", "updated_at").dup
        end

        def revision_payload_columns
          columns = @revision_payload_columns ||= begin
            klass = self.class.revision_class
            klass.column_names - ["id", "created_at", "updated_at", *revision_identity_columns,
              *source_primary_key_columns, revision_version_column.to_s]
          end
          options = self.class.revision_options
          return columns unless options

          columns &= options[:only] if options[:only].any?
          options[:except].any? ? columns - options[:except] : columns
        end

        def revision_payload(values, only = nil, except = nil, snapshot: false)
          columns = revision_payload_columns
          columns &= Array.wrap(only).map(&:to_s) if only
          columns -= Array.wrap(except).map(&:to_s) if except
          payload = values.slice(*columns)
          snapshot ? payload : payload.delete_if { |key, _| deleted_column?(key) }
        end
        private :revision_payload

        def changes_to(version: nil, data: {}, from: 0)
          return data unless version

          column = revision_version_column
          revision = revisions_scope.where(column => from..).where(column => ..version).order(column => :desc).first
          revision ? data.merge(revision_payload(revision.attributes)) : data.dup
        end

        def build_diff(base, current)
          current.each_with_object({"id" => id, "changes" => {}}) do |(k, v), acc|
            next if deleted_column?(k.to_s)
            unless v == base[k]
              acc["changes"][k] = {"old" => base[k], "new" => v}
            end
          end
        end

        def source_primary_key_columns
          @source_primary_key_columns ||= Array(self.class.primary_key).map(&:to_s)
        end
      end
    end
  end
end
