require 'ripper'

module Setup
  class RubyConverter < ConverterTransformation
    include WithSourceOptions
    include SnippetCodeTransformation

    build_in_data_type.referenced_by(:namespace, :name)

    field :source_handler, type: Mongoid::Boolean
    before_save :validates_code

    def validates_configuration
      errors.add(:source_handler, 'is incompatible with isolated execution') if source_handler
      unless target_data_type&.records_model.is_a?(Mongoff::Model)
        errors.add(:target_data_type, 'must use a dynamic records model for isolated execution')
      end
      super
    end

    def validates_code
      if code.bytesize > Cenit::IsolatedRubyRunner::MAX_CODE_BYTES
        errors.add(:code, 'is too large')
      elsif code.blank? || !Ripper.sexp(code)
        errors.add(:code, 'must contain valid Ruby')
      end
      abort_if_has_errors
    end

    def code_extension
      '.rb'
    end

    def execute(options)
      if source_handler || !options[:source]
        raise Cenit::IsolatedRubyRunner::Error, 'Isolated Ruby conversion requires one source record'
      end
      model = target_data_type&.records_model
      unless model.is_a?(Mongoff::Model)
        raise Cenit::IsolatedRubyRunner::Error, 'Isolated Ruby conversion requires a dynamic destination model'
      end

      source = options[:source].default_hash(raw_properties: true, include_blanks: true,
                                            protected: true, plain_properties: true)
      lookup = Cenit::IsolatedRubyLookup.for_converter(self)
      data_types = Cenit::IsolatedRubyDataTypes.new(self)
      algorithms = Cenit::IsolatedRubyAlgorithms.for_converter(self, &data_types.method(:include_algorithm))
      attributes = Cenit::IsolatedRubyRunner.run(code: options[:code], source: source, algorithms: algorithms) do |query|
        if query.is_a?(Hash) && query.key?('file_type')
          data_types.read_file(query)
        elsif query.is_a?(Hash)
          data_types.find(query)
        elsif lookup
          lookup.call(query)
        else
          raise Cenit::IsolatedRubyRunner::Error, 'Lookup is not enabled for this converter'
        end
      end
      target = build_isolated_record(model, attributes)
      fail TargetHandlerTransformation::PersistenceException.new(target) unless target.valid?

      options[:target] = target
    end

    private

    def build_isolated_record(model, attributes)
      unless model.is_a?(Mongoff::Model) && attributes.is_a?(Hash)
        raise Cenit::IsolatedRubyRunner::Error, 'Expected an object of destination attributes'
      end

      model.new.tap do |record|
        attributes.each do |name, value|
          schema = model.property_schema(name)
          if !schema || name.start_with?('_') || %w(id created_at updated_at).include?(name) ||
              Array(model.schema['protected']).include?(name) ||
              schema['virtual'] || schema['readOnly'] || schema['referenced']
            raise Cenit::IsolatedRubyRunner::Error, 'Ruby conversion returned a field that is not writable'
          end

          property_model = model.property_model(name)
          if property_model&.modelable? && !value.nil?
            value =
              if schema['type'] == 'array' && value.is_a?(Array)
                value.map { |item| build_isolated_record(property_model, item) }
              elsif schema['type'] == 'object'
                build_isolated_record(property_model, value)
              else
                raise Cenit::IsolatedRubyRunner::Error, 'Ruby conversion returned an invalid field value'
              end
          end
          assigned = record.[]=(name, value)
          if !value.nil? && assigned.nil?
            raise Cenit::IsolatedRubyRunner::Error, 'Ruby conversion returned an invalid field value'
          end
        end
      end
    end
  end
end
