require 'rails_helper'

describe Setup::Algorithm do

  test_namespace = 'Algorithm Test'

  context "with gVisor configured", if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] do

    it "link calls to other algorithms in the same namespace" do
      n = 3
      ns = "#{test_namespace} SAME"
      prefix = "same_"
      alg = Setup::Algorithm.create!(
        namespace: ns,
        name: "#{prefix}0",
        language: :ruby,
        code: "0"
      )
      1.upto(n) do |i|
        alg = Setup::Algorithm.create!(
          namespace: ns,
          name: "#{prefix}#{i}",
          language: :ruby,
          code: "#{prefix}#{i - 1}"
        )
      end
      expect(alg.run).to eq(0)
    end

    it "link calls to other algorithms with different namespaces" do
      n = 3
      ns = "#{test_namespace} X"
      prefix = "different_"
      alg = Setup::Algorithm.create!(
        namespace: ns,
        name: "#{prefix}0",
        language: :ruby,
        code: "0"
      )
      1.upto(n) do |i|
        alg = Setup::Algorithm.create!(
          namespace: "#{ns} #{i}",
          name: "#{prefix}#{i}",
          language: :ruby,
          code: "#{prefix}#{i - 1}"
        )
      end
      expect(alg.run).to eq(0)
    end

    it 'passes a record to its serialization algorithm as plain data' do
      algorithm = Setup::Algorithm.create!(
        namespace: test_namespace, name: 'to_json', language: :ruby,
        code: 'record.fetch("name")', parameters: [{ name: 'record' }]
      )
      data_type = Setup::JsonDataType.create!(
        namespace: test_namespace, name: 'Serializable Record', records_methods: [algorithm],
        schema: { type: 'object', properties: { name: { type: 'string' } } }
      )

      expect(data_type.records_model.new('name' => 'Cenit').to_json).to eq('Cenit')
    end
  end

  it 'runs standalone Ruby inside gVisor with no network',
     if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] && ENV['CENIT_RUBY_SANDBOX_TEST_ENDPOINT'] do
    address, port = ENV.fetch('CENIT_RUBY_SANDBOX_TEST_ENDPOINT').split(':', 2)
    algorithm = Setup::Algorithm.create!(
      namespace: test_namespace, name: 'sandbox_network', language: :ruby,
      parameters: [{ name: 'address' }, { name: 'port' }],
      code: <<~RUBY
        require 'ipaddr'
        require 'socket'
        addresses = Socket.getifaddrs.filter_map { |interface| interface.addr.ip_address if interface.addr&.ip? }
        begin
          Socket.tcp(address, port, connect_timeout: 1) { raise 'external network is available' }
        rescue Errno::ENETUNREACH, Errno::EHOSTUNREACH, Errno::ETIMEDOUT
          !addresses.empty? && addresses.all? { |ip| IPAddr.new(ip).loopback? }
        end
      RUBY
    )

    expect(algorithm.run([address, Integer(port, 10)])).to be(true)
  end

  context "javascript algorithms" do

    it "execute javascript code" do
      ns = "#{test_namespace} JS"
      cmd = Setup::Algorithm.create!(
        namespace: ns,
        name: 'cmd',
        parameters: [
          { name: 'a', type: 'number' },
          { name: 'b', type: 'number' }
        ],
        language: :javascript,
        code: "var r = a % b; if (r === 0) return b; return cmd(b, r);"
      )
      expect(cmd.run([10, 5])).to eq(5)
      expect(cmd.run([32, 24])).to eq(8)
    end
  end
end
