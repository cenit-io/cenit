require 'json'

module Cenit
  class IsolatedRubyAlgorithms
    MAX_ALGORITHMS = 16

    def self.run(algorithm, input)
      tenant = Tenant.current
      raise IsolatedRubyRunner::Error, 'Isolated Ruby algorithm is not authorized' unless tenant

      registry = new(tenant, algorithm)
      records = {}
      pending = [algorithm]
      until pending.empty?
        linked = pending.shift
        id = linked.id.to_s
        next if records.key?(id)

        registry.authorize!(linked)
        if records.size >= MAX_ALGORITHMS
          raise IsolatedRubyRunner::Error, 'Isolated Ruby algorithm dependency limit exceeded'
        end
        records[id] = linked
        pending.concat(linked.call_links.filter_map(&:link))
      end

      aliases = records.keys.index_with(&:itself)
      aliases[algorithm.id.to_s] = 'entry'
      definitions = records.to_h { |id, record| [aliases.fetch(id), registry.definition(record, aliases)] }
      result = IsolatedRubyRunner.run(code: "{ 'value' => call_algorithm('entry', *source) }",
                                     source: input, algorithms: definitions)
      result.fetch('value')
    end

    def self.for_converter(converter, &block)
      config = ENV['CENIT_RUBY_SANDBOX_ALGORITHMS']
      return {} if config.nil? || config.empty?

      grants = JSON.parse(config)
      unless grants.is_a?(Hash)
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby algorithm configuration'
      end

      tenant = Tenant.current
      return {} unless tenant && converter.persisted?

      scope = "#{tenant.id}/#{converter.id}"
      return {} unless grants.key?(scope)

      new(tenant, converter).definitions(grants.fetch(scope), &block)
    rescue JSON::ParserError, JSON::GeneratorError
      raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby algorithm configuration'
    end

    def initialize(tenant, converter)
      unless converter.origin == :default && converter.tenant_id == tenant.id && User.current
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby algorithm grant'
      end

      @tenant_id = tenant.id
      @ability = Ability.new(User.current)
    end

    def definitions(grants)
      unless grants.is_a?(Hash) && grants.size <= MAX_ALGORITHMS &&
          grants.all? { |name, id| name.match?(/\A[a-z][a-z0-9_]{0,63}\z/) && id.is_a?(String) && id.match?(/\A[0-9a-f]{24}\z/) }
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby algorithm grant'
      end

      aliases = grants.invert
      ids = grants.values.uniq
      algorithms = Setup::Algorithm.in(id: ids).to_a.index_by { |algorithm| algorithm.id.to_s }
      grants.transform_values do |id|
        algorithm = algorithms[id]
        authorize!(algorithm)
        yield algorithm if block_given?
        definition(algorithm, aliases)
      end
    end

    def authorize!(algorithm)
      unless algorithm&.persisted? && algorithm.origin == :default && algorithm.tenant_id == @tenant_id &&
          @ability.can?(:read, algorithm)
        raise IsolatedRubyRunner::Error, 'Isolated Ruby algorithm is not authorized'
      end

      unless algorithm.language == :ruby
        raise IsolatedRubyRunner::Error, 'Isolated algorithms must use Ruby'
      end
    end

    def definition(algorithm, aliases)
      code = algorithm.code
      if code.blank? || code.bytesize > IsolatedRubyRunner::MAX_CODE_BYTES
        raise IsolatedRubyRunner::Error, 'Invalid isolated Ruby algorithm code size'
      end

      links = algorithm.call_links.each_with_object({}) do |link, result|
        if (name = aliases[link.link_id.to_s])
          result[link.name] = name
        end
      end
      parameters = algorithm.parameters.map do |parameter|
        { name: parameter.name, required: !!parameter.required, default_json: JSON.generate(parameter.default.as_json) }
      end

      { code: code, parameters: parameters, links: links }
    end
  end
end
