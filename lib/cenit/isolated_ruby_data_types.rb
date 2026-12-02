module Cenit
  class IsolatedRubyDataTypes
    DENIED = 'Isolated Ruby data type is not authorized'
    MAX_FILE_BYTES = 8 * 1024
    FILE_MEDIA_TYPES = %w[text/csv application/json].freeze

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

      model, readers = authorized_model(Setup::JsonDataType, request['data_type'], Mongoff::Model)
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

      IsolatedRubyLookup.find_record(model, field, value, fields, selectors: read_selectors(model, readers))
    rescue CanCan::Error
      raise IsolatedRubyRunner::Error, DENIED
    end

    def read_file(request)
      unless request.keys.sort == %w[file_type id]
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby file request'
      end

      model, readers = authorized_model(Setup::FileDataType, request['file_type'], Mongoff::GridFs::FileModel)
      id = file_id(model.data_type, request['id'])
      file = model.all.and({ '_id' => id }, *read_selectors(model, readers)).max_time_ms(500).limit(1).first
      unless file && file.id == id && file.file_store == Cenit::FileStore::LocalDb
        raise IsolatedRubyRunner::Error, DENIED
      end

      media_type = file.content_type.to_s.split(';', 2).first.to_s.strip.downcase
      unless FILE_MEDIA_TYPES.include?(media_type)
        raise IsolatedRubyRunner::Error, 'Isolated Ruby file must be CSV or JSON'
      end
      unless file.length.is_a?(Integer) && file.length.between?(0, MAX_FILE_BYTES)
        raise IsolatedRubyRunner::Error, 'Isolated Ruby file is too large'
      end

      text = (file.read(MAX_FILE_BYTES + 1) || '').dup.force_encoding(Encoding::UTF_8)
      unless text.bytesize == file.length && text.valid_encoding? && !text.include?("\0")
        raise IsolatedRubyRunner::Error, 'Isolated Ruby file must contain UTF-8 text'
      end
      text
    rescue CanCan::Error, Mongo::Error
      raise IsolatedRubyRunner::Error, DENIED
    end

    private

    def authorized_model(data_type_class, ref, model_class)
      unless ref.is_a?(String) && ref.bytesize.between?(3, 256)
        raise IsolatedRubyRunner::Error, 'Expected a data type in namespace/name form'
      end
      namespace, _, name = ref.rpartition('/')
      if namespace.empty? || name.empty?
        raise IsolatedRubyRunner::Error, 'Expected a data type in namespace/name form'
      end

      readers = abilities
      matches = data_type_class.where(namespace: namespace, name: name, tenant_id: @tenant.id)
        .select { |data_type| data_type.origin == :default && data_type.namespace == namespace && data_type.name == name }
      data_type = matches.first
      unless matches.one? && readers.all? { |ability| ability.can?(:read, data_type) }
        raise IsolatedRubyRunner::Error, DENIED
      end

      model = data_type.records_model
      unless model.is_a?(model_class) && model.persistable? && data_type.schema['sandbox_read'] != false &&
          model.schema['sandbox_read'] != false && (!@oauth_scope || @oauth_scope.can?(:read, model))
        raise IsolatedRubyRunner::Error, DENIED
      end

      [model, readers]
    end

    def read_selectors(model, readers)
      readers.map { |ability| model.accessible_by(ability, :read).selector.to_h }.reject(&:empty?)
    end

    def file_id(data_type, value)
      case data_type.id_type
      when 'string'
        return value if value.is_a?(String) && value.bytesize.between?(1, IsolatedRubyLookup::MAX_KEY_BYTES)
      when 'integer'
        return value if value.is_a?(Integer) && value.bit_length <= 63
      else
        return BSON::ObjectId.from_string(value) if value.is_a?(String) && value.match?(/\A[0-9a-fA-F]{24}\z/)
      end
      raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby file ID'
    end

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
