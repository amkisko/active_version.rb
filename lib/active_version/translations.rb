require "active_version/translations/translation_record"
require "active_version/translations/has_translations"

module ActiveVersion
  module Translations
    def self.valid_locale?(locale)
      (locale.is_a?(String) || locale.is_a?(Symbol)) && locale.to_s.present?
    end
  end
end
