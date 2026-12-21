module ActiveVersion
  module Translations
    # Concern for models that have translations
    module HasTranslations
      extend ActiveSupport::Concern

      included do
        class_attribute :translation_options, instance_writer: false, default: {}

        def self.normalize_translation_options(options)
          {
            foreign_key: normalize_identity_columns(options[:foreign_key]),
            identity_resolver: options[:identity_resolver],
            table_name: options[:table_name]
          }.compact
        end

        def self.normalize_identity_columns(value)
          return nil if value.nil?
          return value.map(&:to_s) if value.is_a?(Array)

          value.to_s
        end

        def self.has_translations(options = {})
          self.translation_options = normalize_translation_options(options)
          ActiveVersion.registry.register(self, :translations, translation_options)
          @translation_associations_setup = false
          setup_translation_associations if respond_to?(:setup_translation_associations)
        end

        # Class methods
        def self.translation_record?
          false
        end

        # Get translation class name
        def self.translation_class
          @translation_class ||= begin
            class_name = "#{name}Translation"
            klass = class_name.safe_constantize || begin
              table_based_name = "#{table_name.to_s.classify}Translation"
              table_based_name.safe_constantize || raise(NameError, "Could not find translation class #{class_name}")
            end
            apply_translation_table_name!(klass)
            klass
          end
        end

        # Get translation class name as string
        def self.translation_class_name
          translation_class&.name.to_s.presence || "#{name}Translation"
        rescue NameError
          "#{name}Translation"
        end

        def self.apply_translation_table_name!(klass)
          options = ActiveVersion.registry.config_for(self, :translations) || {}
          custom_table_name = options[:table_name]
          return klass unless custom_table_name && klass.respond_to?(:table_name=)

          klass.table_name = custom_table_name.to_s
          klass
        end

        def self.register_translation_column_mappings_from_destination(translation_klass)
          return unless translation_klass.respond_to?(:locale_column_name)
          locale_column = translation_klass.locale_column_name
          return unless locale_column
          ActiveVersion.column_mapper.register(self, :translations, :locale, locale_column)
        end

        # Set up associations (deferred to avoid constantize errors during module inclusion)
        def self.setup_translation_associations
          return if @translation_associations_setup
          @translation_associations_setup = true

          begin
            inverse = nil
            begin
              inverse_name = name.underscore.to_sym
              translation_klass = translation_class
              register_translation_column_mappings_from_destination(translation_klass)
              translation_klass.setup_associations(force: true) if translation_klass.respond_to?(:setup_associations)
              if translation_klass.respond_to?(:source_name) && translation_klass.source_name == inverse_name
                inverse = inverse_name
              end
            rescue NameError
              inverse = nil
            end

            assoc_options = {
              class_name: translation_class_name,
              dependent: :destroy,
              autosave: true,
              inverse_of: inverse || false
            }
            assoc_options[:foreign_key] = translation_klass.source_foreign_key if translation_klass&.respond_to?(:source_foreign_key)
            resolver = translation_klass&.source_primary_key
            if resolver.is_a?(Array)
              assoc_options[:primary_key] = resolver.map(&:to_s)
            elsif resolver.is_a?(String) && resolver.present?
              assoc_options[:primary_key] = resolver
            end

            has_many :translations, **assoc_options

            # Nested attributes (must be after association is set up)
            accepts_nested_attributes_for(:translations,
              reject_if: :all_blank,
              allow_destroy: true)
          rescue NameError
            # Translation class not yet defined, will be set up later
          end
        end

        # Callbacks
        before_validation :copy_values_from_translation, if: :respond_to_copy_values?

        around_save :with_translation_autosave, if: :new_record?
        after_create :update_default_translation

        # Register with version registry
        ActiveVersion.registry.register(self, :translations, translation_options || {})

        # Call setup after class is fully loaded
        setup_translation_associations if name
      end

      module ClassMethods
        # Scope for translated attribute
        def scope_for_translated_attribute(attribute_name, value, locale: I18n.locale)
          return none unless Translations.valid_locale?(locale)
          resolver = translation_class.active_version_translation_schema[:identity_resolver] || translation_options[:identity_resolver]
          if resolver.is_a?(Proc)
            raise ConfigurationError, "Translated scopes require source key columns"
          end

          table = translation_class.table_name
          joins(:translations).where(table => {translation_class.locale_column_name => locale})
            .where(table => {attribute_name => value})
        end

        # Auto-generate scopes for translated attributes
        def translated_scopes(*attribute_names)
          attribute_names.each do |attribute_name|
            define_singleton_method(:"for_translated_#{attribute_name}") do |value, locale: I18n.locale|
              scope_for_translated_attribute(attribute_name, value, locale: locale)
            end

            define_singleton_method(:"find_by_translated_#{attribute_name}") do |value, locale: I18n.locale|
              next unless Translations.valid_locale?(locale)

              scope_for_translated_attribute(attribute_name, value, locale: locale)
                .first || find_by(attribute_name => value)
            end
          end
        end

        # Auto-generate copy methods for translated attributes
        def translated_copies(*attribute_names)
          define_method(:copy_values_from_translation) do
            attribute_names.each do |attribute_name|
              next unless has_attribute?(attribute_name)
              if respond_to?(:will_save_change_to_attribute?) && will_save_change_to_attribute?(attribute_name)
                next
              end
              if respond_to?(:attribute_changed?) && attribute_changed?(attribute_name)
                next
              end
              next if self[attribute_name].present?

              value = translate(attribute_name, locale: I18n.default_locale).presence
              self[attribute_name] = value if value.present?
            end
          end
        end
      end

      # Translate an attribute to a specific locale
      def translate(attr_name, locale: nil, presence_check: nil, fallback: true)
        locale = I18n.locale if locale.nil?
        return unless Translations.valid_locale?(locale)
        return unless self.class.translation_class.attribute_types.key?(attr_name.to_s) || has_attribute?(attr_name)

        requested = translation(locale: locale)
        return requested[attr_name] if requested&.attr_present_for_locale?(locale, attr_name, presence_check)
        return unless fallback

        default = I18n.default_locale
        copy = translation(locale: default) unless default.to_s == locale.to_s
        unless copy&.attr_present_for_locale?(default, attr_name, presence_check)
          copy = translation_candidates(except: [locale.to_s, default.to_s]).find do |candidate|
            language = candidate[candidate.class.locale_column_name]
            candidate.attr_present_for_locale?(language, attr_name, presence_check)
          end
        end
        return unless copy || has_attribute?(attr_name)

        ActiveVersion::Instrumentation.instrument_translation_fallback_used(
          self, attr: attr_name, requested_locale: locale,
          resolved_locale: copy ? copy[copy.class.locale_column_name] : :source
        )
        (copy || self)[attr_name]
      end

      def translation(locale: nil)
        locale = I18n.locale if locale.nil?
        return unless Translations.valid_locale?(locale)

        translation_candidates(locale: locale).first
      end

      def translation_candidates(locale: nil, except: [])
        return enum_for(__method__, locale: locale, except: except) unless block_given?

        klass = self.class.translation_class
        column = klass.locale_column_name
        identity = active_version_translation_identity_map
        pending = association(:translations).target.select(&:changed_for_autosave?)
        pending.each do |row|
          next if row.marked_for_destruction? || !identity.all? { |key, value| row[key] == value }
          language = row[column].to_s
          next if locale && language != locale.to_s
          next if except.include?(language)

          yield row
        end
        return unless persisted?

        if locale
          row = klass.find_by(identity.merge(column => locale))
          yield row if row && !pending.include?(row)
        else
          klass.where(identity).where.not(column => except).find_each(batch_size: 32) do |row|
            yield row unless pending.include?(row)
          end
        end
      end
      private :translation_candidates

      # The source and its nested translations can all request the same default.
      def with_translation_autosave
        previous = @default_translation_checked
        @default_translation_checked = false
        yield
      ensure
        @default_translation_checked = previous
      end
      private :with_translation_autosave

      def update_default_translation
        return if @default_translation_checked
        @default_translation_checked = true if @default_translation_checked == false

        translation_class = self.class.translation_class
        locale_column = translation_class.locale_column_name
        # Autosave may not have assigned the source key to the nested rows yet.
        copies = association(:translations)
        default = I18n.default_locale.to_s
        return if copies.target.any? { |row| row.new_record? && !row.marked_for_destruction? && row[locale_column].to_s == default }

        translation = translation_class.find_or_initialize_by(
          active_version_translation_identity_map.merge(locale_column => default)
        )
        return if translation.persisted?

        # Copy attributes from source to default translation
        translation.assign_attributes(
          attributes.slice(
            *translation.attributes.keys.excluding(
              "id",
              "created_at",
              "updated_at",
              "locale",
              locale_column.to_s,
              *Array(translation.class.source_foreign_key).map(&:to_s)
            )
          )
        )
        translation.save!
        copies.add_to_target(translation) if copies.loaded?
      end

      def active_version_translation_identity_map
        columns = translation_identity_columns
        values = active_version_translation_identity_values

        ActiveVersion::Identity.resolve(columns, values)
      end

      def active_version_translation_identity_values
        resolver = self.class.translation_class.active_version_translation_schema[:identity_resolver] ||
          self.class.translation_options&.[](:identity_resolver)
        return default_translation_identity_values if resolver.nil?

        case resolver
        when Proc
          resolver.arity.zero? ? instance_exec(&resolver) : resolver.call(self)
        when Array
          resolver.map { |column| public_send(column) }
        else
          public_send(resolver)
        end
      end

      def translation_identity_columns
        Array(self.class.translation_class.source_foreign_key).map(&:to_s)
      end

      def default_translation_identity_values
        columns = translation_identity_columns
        return id if columns.one?

        Array(self.class.primary_key).map { |column| self[column] }
      end

      def respond_to_copy_values?
        respond_to?(:copy_values_from_translation, true)
      end
    end
  end
end
