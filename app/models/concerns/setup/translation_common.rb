module Setup
  module TranslationCommon
    extend ActiveSupport::Concern

    include Setup::BulkableTask

    included do

      agent_field :translator, :translator_id

      belongs_to :translator, class_name: Setup::Translator.to_s, inverse_of: nil
    end

    def auto_description
      if (transformation = agent_from_msg)
        action =
          case transformation
            when Template
              'Exporting'
            when UpdaterTransformation
              'Updating'
            when ConverterTransformation
              'Converting'
            when ParserTransformation
              'Parsing'
            else
              "LEGACY #{transformation.type}"
          end
        "#{action} #{data_type_from(message)&.custom_title} with #{transformation.custom_title}"
      else
        super
      end
    end

    def run(message)
      if (translator = agent_from_msg)
        unless message[:options].is_a?(Hash)
          begin
            message[:options] = self.class.parse_options(message[:options].to_s)
          rescue ::Exception => ex
            fail "transformation options #{ex.message}"
          end
        end
        begin
          send('translate_' + translator.type.to_s.downcase, message)
        rescue ::Exception => ex
          Setup::SystemNotification.create_from(ex, "Error executing translator '#{translator.custom_title}'")
          fail "Error executing translator '#{translator.custom_title}' (#{ex.message})"
        end
      else
        fail "Transformation with id #{translator_id} not found"
      end
    end

    module ClassMethods
      def parse_options(options)
        parsed = JSON.parse(options.to_s.presence || '{}')
        raise ArgumentError, 'must be a JSON object' unless parsed.is_a?(Hash)

        parsed.with_indifferent_access
      rescue JSON::ParserError
        raise ArgumentError, 'must be a JSON object'
      end
    end
  end
end
