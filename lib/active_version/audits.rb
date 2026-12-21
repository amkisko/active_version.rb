require "active_version/audits/audit_record"
require "active_version/audits/has_audits"
require "active_version/audits/sql_builder"

module ActiveVersion
  module Audits
    VERSION_PAGE_SIZE = 500

    # Explicit blocks replace request defaults while retaining persistent context.
    def self.context
      persistent = ActiveVersion.store_get(:active_version_persistent_context)
      scoped = ActiveVersion.store_get(:active_version_block_context) || ActiveVersion::RequestStore.version_context
      context = persistent ? persistent.stringify_keys : {}
      context.merge!(scoped.stringify_keys) if scoped
      context
    end
  end
end
