require_relative '../../../lib/cenit/isolated_ruby_runner'

RSpec.describe Cenit::IsolatedRubyRunner do
  it 'requires an explicitly configured image' do
    allow(ENV).to receive(:[]).with('CENIT_RUBY_SANDBOX_IMAGE').and_return(nil)

    expect { described_class.run(code: '{}', source: {}) }
      .to raise_error(described_class::Error, /CENIT_RUBY_SANDBOX_IMAGE/)
  end

  context 'with the isolated runner image configured', if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] do
    it 'passes JSON values and returns only the destination attributes' do
      code = <<~RUBY
        puts 'script log'
        { label: source.fetch('name').upcase, quantity: source.fetch('quantity') }
      RUBY

      expect(described_class.run(code: code, source: { name: 'Cenit', quantity: 3 }))
        .to eq('label' => 'CENIT', 'quantity' => 3)
    end

    it 'has only loopback IP addresses' do
      code = <<~RUBY
        require 'ipaddr'
        require 'socket'
        addresses = Socket.getifaddrs.filter_map do |interface|
          interface.addr.ip_address if interface.addr&.ip?
        end
        { addresses_present: !addresses.empty?, only_loopback: addresses.all? { |ip| IPAddr.new(ip).loopback? } }
      RUBY

      expect(described_class.run(code: code, source: {}))
        .to eq('addresses_present' => true, 'only_loopback' => true)
    end

    it 'exchanges lookup results and missing keys over standard input and output' do
      code = "{ found: lookup('known'), missing: lookup('absent') }"
      result = described_class.run(code: code, source: {}) do |key|
        { 'label' => 'Allowed' } if key == 'known'
      end

      expect(result).to eq('found' => { 'label' => 'Allowed' }, 'missing' => nil)
    end

    it 'executes authorized Ruby in the same process and shares the lookup capability' do
      algorithm_code = <<~RUBY
        require 'ipaddr'
        require 'socket'
        addresses = Socket.getifaddrs.filter_map { |interface| interface.addr.ip_address if interface.addr&.ip? }
        raise 'Unexpected network access' if addresses.empty? || addresses.any? { |ip| !IPAddr.new(ip).loopback? }
        return [Process.pid, lookup(key).fetch('label') + suffix]
      RUBY
      algorithms = {
        'enrich' => {
          code: algorithm_code,
          parameters: [
            { name: 'key', required: true, default_json: 'null' },
            { name: 'suffix', required: false, default_json: '"!"' }
          ],
          links: {}
        }
      }
      code = "pid, label = call_algorithm('enrich', 'known'); { same_process: pid == Process.pid, label: label }"
      result = described_class.run(code: code, source: {}, algorithms: algorithms) do |key|
        { 'label' => 'Allowed' } if key == 'known'
      end

      expect(result).to eq('same_process' => true, 'label' => 'Allowed!')
    end

    it 'fails calls to an alias outside the algorithm grant' do
      expect { described_class.run(code: "call_algorithm('missing')", source: {}) }
        .to raise_error(described_class::Error)
    end

    it 'rejects requests beyond the lookup budget before invoking the handler again' do
      count = 0
      code = "17.times { lookup('key') }; {}"

      expect do
        described_class.run(code: code, source: {}) { count += 1 }
      end.to raise_error(described_class::Error, /lookup limit/)
      expect(count).to eq(16)
    end

    it 'fails when the script calls lookup without a grant' do
      expect { described_class.run(code: "lookup('key')", source: {}) }
        .to raise_error(described_class::Error)
    end

    it 'fails when the script does not return an object' do
      expect { described_class.run(code: '[]', source: {}) }
        .to raise_error(described_class::Error)
    end

    it 'terminates a script that does not finish in time' do
      expect { described_class.run(code: 'sleep 60', source: {}) }
        .to raise_error(described_class::Error, /exit status|time limit/)
    end

    it 'rejects an oversized result' do
      code = "{ label: 'a' * #{described_class::MAX_OUTPUT_BYTES} }"

      expect { described_class.run(code: code, source: {}) }
        .to raise_error(described_class::Error, /output is too large/)
    end
  end
end
