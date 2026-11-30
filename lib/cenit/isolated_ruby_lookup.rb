require 'json'

module Cenit
  class IsolatedRubyLookup
    MAX_KEY_BYTES = 256
    MAX_FIELDS = 16
    SCALAR_TYPES = %w(string integer number boolean).freeze

    def self.scalar_field?(model, field)
      return false unless field.is_a?(String) && field.match?(/\A[a-zA-Z][a-zA-Z0-9_]*\z/) &&
                          !%w(id created_at updated_at).include?(field) &&
                          !Array(model.schema['protected']).include?(field)

      schema = model.property_schema(field)
      schema && SCALAR_TYPES.include?(schema['type']) && !schema['referenced'] &&
        !schema['virtual'] && !schema['writeOnly']
    end

    def self.find_record(model, key_field, key, fields, selectors: [])
      projection = (fields + [key_field]).to_h { |field| [field, 1] }.merge('_id' => 0)
      selector = { key_field => key, '_type' => model.to_s }
      selector = { '$and' => [selector, *selectors] } unless selectors.empty?
      matches = model.collection.find(selector, projection: projection, collation: { locale: 'simple' },
                                      max_time_ms: 500).limit(2).to_a
      raise IsolatedRubyRunner::Error, 'Isolated Ruby lookup key is ambiguous' if matches.size > 1
      return unless matches.first && matches.first[key_field] == key

      matches.first.slice(*fields).select do |_, value|
        value.nil? || value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Float) ||
          value == true || value == false
      end
    rescue Mongo::Error
      raise IsolatedRubyRunner::Error, 'Isolated Ruby lookup failed'
    end

    def self.for_converter(converter)
      config = ENV['CENIT_RUBY_SANDBOX_LOOKUPS']
      return if config.nil? || config.empty?

      grants = JSON.parse(config)
      unless grants.is_a?(Hash)
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby lookup configuration'
      end

      tenant = Tenant.current
      return unless tenant && converter.persisted?

      scope = "#{tenant.id}/#{converter.id}"
      new(grants.fetch(scope), converter, tenant) if grants.key?(scope)
    rescue JSON::ParserError
      raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby lookup configuration'
    end

    def initialize(grant, converter, tenant)
      unless grant.is_a?(Hash) && grant['data_type_id'].is_a?(String) &&
          grant['data_type_id'].match?(/\A\h{24}\z/) &&
          converter.origin == :default && converter.tenant_id == tenant.id
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby lookup grant'
      end

      data_type = Setup::JsonDataType.where(id: grant['data_type_id']).first
      ability = Ability.new(User.current) if User.current
      unless data_type && data_type.origin == :default && data_type.tenant_id == tenant.id &&
          ability&.can?(:read, data_type)
        raise IsolatedRubyRunner::Error, 'Isolated Ruby lookup data type is not authorized'
      end

      @model = data_type.records_model
      unless @model.is_a?(Mongoff::Model) && @model.persistable? && ability.can?(:read, @model)
        raise IsolatedRubyRunner::Error, 'Isolated Ruby lookup data type is not authorized'
      end

      @key_field = grant['key']
      @fields = grant['fields']
      unless @fields.is_a?(Array) && @fields.length.between?(1, MAX_FIELDS) &&
          [@key_field, *@fields].all? { |field| self.class.scalar_field?(@model, field) && !@model.property_schema(field)['format'] } &&
          @model.property_schema(@key_field)['type'] == 'string'
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby lookup fields'
      end
    end

    def call(key)
      unless key.is_a?(String) && key.bytesize.between?(1, MAX_KEY_BYTES)
        raise IsolatedRubyRunner::Error, 'Isolated Ruby lookup requires a nonempty string key'
      end

      self.class.find_record(@model, @key_field, key, @fields)
    end
  end
end
