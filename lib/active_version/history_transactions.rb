# frozen_string_literal: true

module ActiveVersion
  module HistoryTransactions
    extend ActiveSupport::Concern

    included do
      around_save :with_history_transaction, if: :persisted?
      around_destroy :with_history_transaction, prepend: true
      before_destroy :check_revision_owner
    end

    private

    # A savepoint may recover the connection, but the caller still needs the cancellation.
    def propagate_history_interruption!(error)
      case error
      when ActiveRecord::QueryAborted, ActiveRecord::LockWaitTimeout, ActiveRecord::TransactionRollbackError
        raise error
      end
    end

    # Dependent revisions can be deleted even when history callbacks are disabled.
    def check_revision_owner
      return unless persisted? && self.class.respond_to?(:revision_options) && self.class.revision_options

      resolver = self.class.revision_identity_resolver
      history_before_write(resolver) { [] } if resolver
    end

    # An outer transaction may still commit after a callback aborts or the
    # caller rescues a conflict. Undo any earlier history writes in this save.
    def with_history_transaction
      previous = @active_version_history_before
      @active_version_history_before = nil
      Identity.check_key!(self) if persisted?
      self.class.transaction(requires_new: true) do
        raise ActiveRecord::Rollback unless yield
      end
    ensure
      @active_version_history_before = previous
    end

    # A writer may have committed between loading the object and acquiring the lock.
    # Share the locked projection only within this save, preserving pending attributes.
    def history_before_write(resolver = nil)
      return unless self.class.primary_key

      fields = Identity.source_columns(self.class, resolver) if resolver
      columns = yield
      columns |= fields if fields
      stored = locked_history_fields(columns, fields&.any?)
      if fields&.any? { |name| stored.fetch(name) != self[name] }
        raise ActiveRecord::StaleObjectError.new(self, "update")
      end
      stored
    end

    def locked_history_fields(columns, verify_identity)
      postgres = self.class.connection.adapter_name == "PostgreSQL"
      key = self.class.primary_key

      previous = @active_version_history_before
      return previous if previous && columns.all? { |name| previous.key?(name) }

      columns &= self.class.column_names
      # Even without row locks, complete partial reads and check the live branch before pruning.
      return if !postgres && !verify_identity && !@active_version_pointer && partial_updates? && columns.all? { |name| has_attribute?(name) }
      columns = Array(key) if columns.empty?
      source = self.class.where(key => (key.is_a?(Array) ? [id_in_database] : id_in_database))
      rows = if postgres
        source.lock("FOR NO KEY UPDATE").pluck(*columns)
      else
        self.class.uncached { source.pluck(*columns) }
      end
      raise ActiveRecord::RecordNotFound, "Could not lock history source" if rows.empty?

      values = columns.one? ? rows : rows.first
      stored = {}
      columns.each_with_index { |name, index| stored[name] = values[index] }
      @active_version_history_before = stored
    end
  end
end
