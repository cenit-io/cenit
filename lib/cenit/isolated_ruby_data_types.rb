module Cenit
  class IsolatedRubyDataTypes
    DENIED = 'Isolated Ruby data type is not authorized'

    def initialize(converter)
      @code_records = [converter]
      @tenant = Tenant.current
      @actor = User.current
      @oauth_scope = Cenit::OauthScope.current
    end

    def include_algorithm(algorithm)
      @code_records << algorithm
    end

    def find(request)
      unless request.size == 3 && %w[data_type field value].all? { |key| request.key?(key) }
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby data type request'
      end

      ref = request['data_type']
      unless ref.is_a?(String) && ref.bytesize.between?(3, 256)
        raise IsolatedRubyRunner::Error, 'Expected a data type in namespace/name form'
      end
      namespace, _, name = ref.rpartition('/')
      if namespace.empty? || name.empty?
        raise IsolatedRubyRunner::Error, 'Expected a data type in namespace/name form'
      end

      readers = abilities
      matches = Setup::JsonDataType.where(namespace: namespace, name: name, tenant_id: @tenant.id)
        .select { |data_type| data_type.origin == :default && data_type.namespace == namespace && data_type.name == name }
      data_type = matches.first
      unless matches.one? && readers.all? { |ability| ability.can?(:read, data_type) }
        raise IsolatedRubyRunner::Error, DENIED
      end

      model = data_type.records_model
      unless model.is_a?(Mongoff::Model) && model.persistable? && data_type.schema['sandbox_read'] != false &&
          model.schema['sandbox_read'] != false && (!@oauth_scope || @oauth_scope.can?(:read, model))
        raise IsolatedRubyRunner::Error, DENIED
      end

      fields = model.properties.select do |field|
        next false unless IsolatedRubyLookup.scalar_field?(model, field)

        schema = model.property_schema(field)
        schema['sandbox_read'] != false && !schema.dig('edi', 'discard') &&
          !%w(date date-time time).include?(schema['format'])
      end
      field = request['field']
      value = request['value']
      unless fields.include?(field) && valid_value?(value, model.property_schema(field)['type'])
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby data type search field or value'
      end

      selectors = readers.map { |ability| model.accessible_by(ability, :read).selector.to_h }
      IsolatedRubyLookup.find_record(model, field, value, fields, selectors: selectors.reject(&:empty?))
    rescue CanCan::Error
      raise IsolatedRubyRunner::Error, DENIED
    end

    private

    def abilities
      @abilities ||= begin
        raise IsolatedRubyRunner::Error, DENIED unless @actor && @tenant

        publishers = @code_records.flat_map do |record|
          [record, record.snippet].map do |artifact|
            unless artifact&.persisted? && artifact.origin == :default && artifact.tenant_id == @tenant.id
              raise IsolatedRubyRunner::Error, DENIED
            end
            artifact.updater || artifact.creator || raise(IsolatedRubyRunner::Error, DENIED)
          end
        end
        ([@actor] + publishers).uniq(&:id).map do |user|
          unless user.id == @tenant.owner_id || user.account_ids.include?(@tenant.id) || user.super_admin?
            raise IsolatedRubyRunner::Error, DENIED
          end
          Ability.new(user)
        end
      end
    end

    def valid_value?(value, type)
      case type
      when 'string'
        value.is_a?(String) && value.bytesize <= IsolatedRubyLookup::MAX_KEY_BYTES
      when 'integer'
        value.is_a?(Integer) && value.bit_length <= 63
      when 'number'
        (value.is_a?(Integer) && value.bit_length <= 63) || (value.is_a?(Float) && value.finite?)
      when 'boolean'
        value == true || value == false
      end
    end
  end
end
