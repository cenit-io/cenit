require 'rails_helper'
require 'ipaddr'
require 'rbconfig'
require 'tempfile'
require 'timeout'

RSpec.describe 'Cenit RabbitMQ worker with gVisor', if: ENV['CENIT_RUBY_WORKER_AMQP_TEST'] == '1' do
  it 'consumes a flow over AMQP, reads an authorized file without networking, and saves the target' do
    previous_scope = Cenit::OauthScope.current
    namespace = "AMQP gVisor #{SecureRandom.hex(4)}"
    address, port = ENV.fetch('CENIT_RUBY_SANDBOX_TEST_ENDPOINT').split(':', 2)
    address = IPAddr.new(address).to_s
    port = Integer(port, 10)
    algorithm = Setup::Algorithm.create!(
      namespace: namespace, name: 'format_label', language: :ruby, parameters: [{ name: 'label' }],
      code: <<~RUBY
        require 'ipaddr'
        require 'socket'
        addresses = Socket.getifaddrs.filter_map { |interface| interface.addr.ip_address if interface.addr&.ip? }
        raise 'Expected only loopback addresses' if addresses.empty? || addresses.any? { |ip| !IPAddr.new(ip).loopback? }
        begin
          Socket.tcp(#{address.inspect}, #{port}, connect_timeout: 1) { raise 'Unexpected external connection' }
        rescue Errno::ENETUNREACH, Errno::EHOSTUNREACH, Errno::ETIMEDOUT
          [label.upcase, Process.pid]
        end
      RUBY
    )
    schema = { type: 'object', properties: { name: { type: 'string' } }, required: ['name'] }
    source_type = Setup::JsonDataType.create!(namespace: namespace, name: 'Source', schema: {
      type: 'object', properties: { name: { type: 'string' }, file_id: { type: 'string' } },
      required: %w[name file_id]
    })
    target_type = Setup::JsonDataType.create!(namespace: namespace, name: 'Target', schema: schema)
    file_type = Setup::FileDataType.create!(namespace: namespace, name: 'Statements')
    file = file_type.new_from("reference,amount\nCenit,42\n", 'filename' => 'bank.csv', 'contentType' => 'text/csv')
    file.save!
    converter = Setup::RubyConverter.create!(
      namespace: namespace, name: 'converter', source_data_type: source_type, target_data_type: target_type,
      code: <<~RUBY
        require 'csv'
        statement = cenit.file_type(#{("#{namespace}/Statements").inspect}).read_text(source.fetch('file_id'))
        row = CSV.parse(statement, headers: true).find { |entry| entry['reference'] == source.fetch('name') }
        label, pid = call_algorithm('format', source.fetch('name'))
        raise 'Algorithm ran in another process' unless pid == Process.pid
        { name: [label, row.fetch('amount')].join(':') }
      RUBY
    )
    flow = Setup::Flow.create!(namespace: namespace, name: 'flow', translator: converter, active: true)
    source = source_type.records_model.new('name' => 'Cenit', 'file_id' => file.id.to_s)
    expect(source.save).to be(true)
    expect(Cenit::Rabbit.init).to be(true)
    expect(Cenit::Rabbit.queue.consumer_count).to eq(0)

    scope = "#{Tenant.current.id}/#{converter.id}"
    approvals = JSON.generate(scope => { 'format' => algorithm.id.to_s })
    Tempfile.create('cenit-amqp-worker') do |log|
      pid = Process.spawn({ 'CENIT_RUBY_SANDBOX_ALGORITHMS' => approvals }, RbConfig.ruby,
                          Rails.root.join('bin/cenit-worker').to_s, out: log.path, err: [:child, :out])
      worker = Process.detach(pid)
      begin
        Timeout.timeout(45) do
          until Cenit::Rabbit.queue.consumer_count == 1
            raise 'Worker exited before subscribing' unless worker.alive?

            sleep 0.2
          end
        end
        run_flow = lambda do |readable_type|
          criteria = JSON.generate('_id' => { '$in' => [readable_type.id.to_s] })
          Cenit::OauthScope.current = Cenit::OauthScope.new("read #{criteria}")
          execution = flow.process(source_id: source.id.to_s, asynchronous: true)
          Timeout.timeout(20) do
            sleep 0.2 until Setup::Task::FINISHED_STATUS.include?(execution.reload.status)
          end
          expect(TaskToken.where(task_id: execution.task_id)).to be_empty
          execution
        end

        expect(run_flow.call(file_type).status).to eq(:completed)
        expect(target_type.records_model.all.map { |record| record['name'] }).to eq(['CENIT:42'])

        denied = run_flow.call(source_type)
        expect(denied.task.notifications.map(&:message))
          .to include(a_string_matching(/data type is not authorized/i))
        expect(target_type.records_model.all.map { |record| record['name'] }).to eq(['CENIT:42'])
      rescue StandardError => error
        raise "#{error.message}\nWorker log:\n#{File.read(log.path)}"
      ensure
        if worker.alive?
          Process.kill('TERM', pid)
          Process.kill('KILL', pid) unless worker.join(5)
        end
      end
    end
  ensure
    Cenit::OauthScope.current = previous_scope
    Cenit::Rabbit.close
  end
end
