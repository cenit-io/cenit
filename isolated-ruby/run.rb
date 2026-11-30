require 'json'
require_relative 'algorithms'

request = JSON.parse(STDIN.gets)
source = request.fetch('source')

# Reserve stdout for the result and keep ordinary script output out of the protocol.
result_io = STDOUT.dup
result_io.sync = true
STDOUT.reopen(STDERR)
define_singleton_method(:lookup) do |key|
  raise 'Lookup is not enabled for this converter' unless request['lookup']

  result_io.puts(JSON.generate(lookup: key))
  JSON.parse(STDIN.gets).fetch('value')
end

algorithms = SandboxAlgorithms.new(request.fetch('algorithms', {}), method(:lookup))
define_singleton_method(:call_algorithm, &algorithms.method(:call))
define_singleton_method(:cenit, &algorithms.method(:cenit))

attributes = eval(request.fetch('code'), binding, '(isolated Ruby converter)', 1)
abort 'Expected an object of destination attributes' unless attributes.is_a?(Hash)

if request['lookup']
  result_io.puts(JSON.generate(result: attributes))
else
  result_io.write(JSON.generate(attributes))
end
