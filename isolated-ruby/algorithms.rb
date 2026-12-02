class SandboxAlgorithms
  attr_reader :cenit

  def initialize(definitions, lookup)
    @definitions = definitions
    @lookup = lookup
    @cenit = SandboxCenit.new(lookup)
  end

  def call(name, *args)
    definition = @definitions.fetch(name.to_s) { raise ArgumentError, 'Algorithm is not authorized' }
    parameters = definition.fetch('parameters')
    required = parameters.count { |parameter| parameter.fetch('required') }
    if args.size < required
      raise ArgumentError, "Expected at least #{required} arguments for sandbox algorithm #{name}"
    end

    context = Context.new(self, @lookup, definition.fetch('links'))
    scope = context.script_binding
    scope.local_variable_set(:args, args)
    parameters.each_with_index do |parameter, index|
      value = index < args.size ? args[index] : JSON.parse(parameter.fetch('default_json'))
      scope.local_variable_set(parameter.fetch('name'), value)
    end
    eval("-> do\n#{definition.fetch('code')}\nend", scope, "(sandbox algorithm #{name})", 0).call
  end

  class Context
    def initialize(algorithms, lookup, links)
      @algorithms = algorithms
      @lookup = lookup
      @links = links
    end

    def script_binding
      binding
    end

    def lookup(key)
      @lookup.call(key)
    end

    def call_algorithm(name, *args)
      @algorithms.call(name, *args)
    end

    def cenit
      @algorithms.cenit
    end

    private

    def method_missing(name, *args, &block)
      return super unless @links.key?(name.to_s) && !block

      call_algorithm(@links.fetch(name.to_s), *args)
    end

    def respond_to_missing?(name, include_private)
      @links.key?(name.to_s) || super
    end
  end
end

class SandboxCenit
  def initialize(lookup)
    @lookup = lookup
  end

  def data_type(name)
    DataType.new(name, @lookup)
  end

  def file_type(name)
    FileType.new(name, @lookup)
  end

  class DataType
    def initialize(name, lookup)
      @name = name
      @lookup = lookup
    end

    def find_by(field, value)
      @lookup.call(data_type: @name, field: field, value: value)
    end
  end

  class FileType
    def initialize(name, lookup)
      @name = name
      @lookup = lookup
    end

    def read_text(id)
      @lookup.call(file_type: @name, id: id)
    end
  end
end
