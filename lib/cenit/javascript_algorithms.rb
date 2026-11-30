module Cenit
  class JavascriptAlgorithms
    def self.run(algorithm, input)
      definitions = {}
      pending = [algorithm]
      until pending.empty?
        current = pending.shift
        next if definitions.key?(current.id)

        links = current.call_links.filter_map do |call_link|
          linked = call_link.link
          next unless linked&.language == :javascript

          pending << linked
          "function #{call_link.name}(...values) { return scripts[#{linked.id.to_s.to_json}](...values); }"
        end
        parameters = current.parameters.map.with_index do |parameter, index|
          "var #{parameter.name} = values.length > #{index} ? values[#{index}] : #{parameter.default.to_json};"
        end
        definitions[current.id] = <<~JS
          scripts[#{current.id.to_s.to_json}] = function(...values) {
            if (values.length < #{current.required_parameters_size}) throw new Error('Missing algorithm argument');
            #{parameters.join("\n")}
            #{links.join("\n")}
            #{current.code}
          };
        JS
      end

      context = MiniRacer::Context.new
      context.eval(<<~JS, thread_safe: true)
        (function() {
          const scripts = Object.create(null);
          #{definitions.values.join("\n")}
          return scripts[#{algorithm.id.to_s.to_json}](...#{input.to_json});
        })()
      JS
    ensure
      context&.dispose
    end
  end
end
