require 'rails_helper'
require 'ipaddr'

RSpec.describe Setup::RubyConverter do
  before(:all) do
    described_class.build_in_data_type.db_data_type(true)
  end

  let(:namespace) { "Isolated Ruby Conversion #{SecureRandom.hex(4)}" }
  let(:source_type) do
    Setup::JsonDataType.create!(namespace: namespace, name: 'Source', schema: {
      type: 'object', properties: { name: { type: 'string' } }
    })
  end
  let(:target_type) do
    Setup::JsonDataType.create!(namespace: namespace, name: 'Destination', schema: {
      type: 'object',
      required: ['label'],
      properties: {
        label: { type: 'string', minLength: 1 },
        items: { type: 'array', items: {
          type: 'object', properties: { quantity: { type: 'integer' } }
        } }
      }
    })
  end
  let(:source) { source_type.records_model.new('name' => 'Cenit') }
  let(:converter) do
    described_class.create!(namespace: namespace, name: 'convert',
                            source_data_type: source_type, target_data_type: target_type,
                            code: '{ label: source.fetch("name") }')
  end

  it 'runs by record and returns the validated, persisted target' do
    allow(Cenit::IsolatedRubyRunner).to receive(:run)
      .with(code: converter.code, source: include('name' => 'Cenit'), algorithms: {})
      .and_return('label' => 'CENIT', 'items' => [{ 'quantity' => 2 }])
    input = source
    expect(Setup::Observer).not_to receive(:lookup)

    target = converter.run(object: input, discard_events: true)

    expect(target_type.records_model.where(id: target.id).first['label']).to eq('CENIT')
    expect(target['items'].to_a.first['quantity']).to eq(2)
  end

  it 'validates an unsaved preview' do
    allow(Cenit::IsolatedRubyRunner).to receive(:run).and_return('label' => 'CENIT')

    target = converter.run(object: source, save_result: false)

    expect(target).to be_new_record
    expect(target_type.records_model.count).to eq(0)
  end

  it 'rejects an invalid target before saving it' do
    allow(Cenit::IsolatedRubyRunner).to receive(:run).and_return('label' => '')

    expect { converter.run(object: source, save_result: false) }
      .to raise_error(Setup::TargetHandlerTransformation::PersistenceException)
    expect(target_type.records_model.count).to eq(0)
  end

  it 'rejects attributes outside the destination schema' do
    allow(Cenit::IsolatedRubyRunner).to receive(:run)
      .and_return('label' => 'CENIT', 'items' => [{ 'unknown' => true }])

    expect { converter.run(object: source) }.to raise_error(Cenit::IsolatedRubyRunner::Error, /writable/)
    expect(target_type.records_model.count).to eq(0)
  end

  it 'rejects bulk configuration' do
    bulk_converter = described_class.new(namespace: namespace, name: 'bulk',
                                          source_data_type: source_type, target_data_type: target_type,
                                          source_handler: true, code: '{}')

    expect(bulk_converter.save).to be(false)
    expect(bulk_converter.errors[:source_handler]).to include('is incompatible with isolated execution')
  end

  it 'fails the conversion when the runner errors' do
    allow(Cenit::IsolatedRubyRunner).to receive(:run).and_raise(Cenit::IsolatedRubyRunner::Error)

    expect { converter.run(object: source) }.to raise_error(Cenit::IsolatedRubyRunner::Error)
    expect(target_type.records_model.count).to eq(0)
  end

  it 'persists a result from the real container', if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] do
    target = converter.run(object: source)

    expect(target_type.records_model.where(id: target.id).first['label']).to eq('Cenit')
  end

  context 'with conventional tenant data access' do
    let(:catalog_schema) do
      {
        type: 'object',
        protected: ['confidential'],
        properties: {
          name: { type: 'string' },
          label: { type: 'string' },
          visible: { type: 'boolean' },
          confidential: { type: 'string' },
          private_note: { type: 'string', sandbox_read: false },
          secret: { type: 'string', writeOnly: true },
          detail: { type: 'object', properties: { value: { type: 'string' } } }
        }
      }
    end
    let(:catalog) { Setup::JsonDataType.create!(namespace: namespace, name: 'Catalog', schema: catalog_schema) }
    let(:query) { { 'data_type' => "#{namespace}/Catalog", 'field' => 'name', 'value' => 'Cenit' } }
    let(:foreign_catalog) do
      account = Account.new_for_create(owner: User.current, owner_id: User.current.id, name: "#{namespace} convention tenant")
      account.save!
      account.switch do
        Setup::JsonDataType.create!(namespace: namespace, name: 'Foreign', schema: catalog_schema).tap do |data_type|
          expect(data_type.records_model.new('name' => 'Cenit', 'label' => 'Foreign result', 'visible' => true).save).to be(true)
        end
      end
    end

    before do
      expect(catalog.records_model.new('name' => 'Cenit', 'label' => 'Convention result', 'visible' => true,
                                       'confidential' => 'protected', 'private_note' => 'private',
                                       'secret' => 'write only').save).to be(true)
    end

    it 'reads by exact equality and projects only readable scalar fields' do
      data_types = Cenit::IsolatedRubyDataTypes.new(converter)
      expect(data_types.find(query)).to eq('name' => 'Cenit', 'label' => 'Convention result', 'visible' => true)
      expect(data_types.find(query.merge('value' => 'cenit'))).to be_nil
      expect { data_types.find(query.merge('field' => 'private_note')) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /search field/)
      expect { data_types.find(query.merge('value' => { '$ne' => '' })) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /search field/)
    end

    it 'denies an OAuth scope without read access' do
      previous_scope = Cenit::OauthScope.current
      Cenit::OauthScope.current = Cenit::OauthScope.new('update')
      expect { Cenit::IsolatedRubyDataTypes.new(converter).find(query) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
    ensure
      Cenit::OauthScope.current = previous_scope
    end

    it 'excludes records outside the user read scope before testing uniqueness' do
      expect(catalog.records_model.new('name' => 'Cenit', 'label' => 'Hidden row', 'visible' => false).save).to be(true)
      scoped_ability = Class.new { include CanCan::Ability }.new
      scoped_ability.can(:read, Setup::JsonDataType)
      scoped_ability.can(:read, Mongoff::Model, visible: true)
      persisted_converter = converter
      allow(Ability).to receive(:new).with(User.current).and_return(scoped_ability)

      expect(Cenit::IsolatedRubyDataTypes.new(persisted_converter).find(query))
        .to include('label' => 'Convention result')
    end

    it 'does not resolve a data type in another tenant' do
      ref = "#{foreign_catalog.namespace}/#{foreign_catalog.name}"
      expect { Cenit::IsolatedRubyDataTypes.new(converter).find(query.merge('data_type' => ref)) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
    end

    it 'enforces tenant, user, OAuth, and network isolation during a complete conventional flow',
       if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] && ENV['CENIT_RUBY_SANDBOX_TEST_ENDPOINT'] do
      previous_scope = Cenit::OauthScope.current
      address, port = ENV.fetch('CENIT_RUBY_SANDBOX_TEST_ENDPOINT').split(':', 2)
      address = IPAddr.new(address).to_s
      port = Integer(port, 10)
      foreign_ref = "#{foreign_catalog.namespace}/#{foreign_catalog.name}"
      converter.update!(code: <<~RUBY)
        require 'ipaddr'
        require 'socket'
        addresses = Socket.getifaddrs.filter_map { |interface| interface.addr.ip_address if interface.addr&.ip? }
        raise 'Unexpected network access' if addresses.empty? || addresses.any? { |ip| !IPAddr.new(ip).loopback? }
        begin
          Socket.tcp(#{address.inspect}, #{port}, connect_timeout: 1) { raise 'Unexpected connection' }
        rescue Errno::ENETUNREACH, Errno::EHOSTUNREACH, Errno::ETIMEDOUT
          # The TCP control is reachable only from the Docker bridge.
        end

        name = source.fetch('name')
        ref = name == 'foreign' ? #{foreign_ref.inspect} : #{query.fetch('data_type').inspect}
        record = cenit.data_type(ref).find_by('name', name == 'foreign' ? 'Cenit' : name)
        raise 'Unexpected catalog fields' if record && record.keys.sort != %w[label name visible]
        { label: record ? record.fetch('label') : '' }
      RUBY
      flow = Setup::Flow.create!(namespace: namespace, name: 'convention_flow', translator: converter, active: true)
      expect(source.save).to be(true)
      hidden_source = source_type.records_model.new('name' => 'hidden')
      foreign_source = source_type.records_model.new('name' => 'foreign')
      expect(hidden_source.save).to be(true)
      expect(foreign_source.save).to be(true)
      expect(catalog.records_model.new('name' => 'Cenit', 'label' => 'Hidden duplicate', 'visible' => false).save).to be(true)
      expect(catalog.records_model.new('name' => 'hidden', 'label' => 'Hidden result', 'visible' => false).save).to be(true)

      read_policy = Class.new { include CanCan::Ability }.new
      read_policy.can(:read, Setup::JsonDataType)
      read_policy.can(:read, Mongoff::Model, visible: true)
      allow(Ability).to receive(:new).with(User.current).and_return(read_policy)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('CENIT_RUBY_SANDBOX_LOOKUPS').and_return(nil)

      run_flow = lambda do |record, scope|
        Cenit::OauthScope.current = Cenit::OauthScope.new(scope)
        execution = flow.process(source_id: record.id.to_s, asynchronous: true)
        token = TaskToken.where(task_id: execution.task.id).first
        expect(token.execution_oauth_scope).to eq(Cenit::OauthScope.current.to_s)
        Cenit::OauthScope.current = nil
        Cenit::Rabbit.process_message(token.token)
        execution.reload
      end

      catalog_read = "read #{JSON.generate('_id' => { '$in' => [catalog.id.to_s] })}"
      expect(run_flow.call(source, catalog_read).status).to eq(:completed)
      expect(target_type.records_model.all.map { |record| record['label'] }).to eq(['Convention result'])

      hidden_execution = run_flow.call(hidden_source, catalog_read)
      expect(hidden_execution.task.notifications.map(&:message))
        .to include(a_string_matching(/Error translating record.*label/i))
      expect(target_type.records_model.count).to eq(1)

      other_read = "read #{JSON.generate('_id' => { '$in' => [source_type.id.to_s] })}"
      wrong_scope_execution = run_flow.call(source, other_read)
      expect(wrong_scope_execution.task.notifications.map(&:message))
        .to include(a_string_matching(/Error translating record.*data type is not authorized/i))
      expect(target_type.records_model.count).to eq(1)

      foreign_execution = run_flow.call(foreign_source, 'read')
      expect(foreign_execution.task.notifications.map(&:message))
        .to include(a_string_matching(/Error translating record.*data type is not authorized/i))
      expect(target_type.records_model.all.map { |record| record['label'] }).to eq(['Convention result'])
    ensure
      Cenit::OauthScope.current = previous_scope
    end
  end

  context 'with tenant file access by convention' do
    let(:file_type) { Setup::FileDataType.create!(namespace: namespace, name: 'Statements') }
    let(:contents) { "reference,amount\nCenit,42\n" }
    let(:file) do
      file_type.new_from(contents, 'filename' => 'bank.csv', 'contentType' => 'text/csv').tap(&:save!)
    end
    let(:query) { { 'file_type' => "#{namespace}/Statements", 'id' => file.id.to_s } }

    def convert_using_file_request(request)
      allow(Cenit::IsolatedRubyRunner).to receive(:run) do |**_, &lookup|
        { 'label' => lookup.call(request) }
      end
      converter.run(object: source)
    end

    def read_scope_for(type)
      Cenit::OauthScope.new("read #{JSON.generate('_id' => { '$in' => [type.id.to_s] })}")
    end

    it 'reads a stored CSV under a matching OAuth scope and persists the destination' do
      previous_scope = Cenit::OauthScope.current
      Cenit::OauthScope.current = read_scope_for(file_type)

      target = convert_using_file_request(query)

      expect(target_type.records_model.where(id: target.id).first['label']).to eq(contents)
    ensure
      Cenit::OauthScope.current = previous_scope
    end

    it 'returns UTF-8 JSON as text and supports string file IDs' do
      strings = Setup::FileDataType.create!(namespace: namespace, name: 'Strings', id_type: 'string')
      json = '{"city":"Bogotá"}'
      strings.new_from(json, 'id' => 'daily.json', 'contentType' => 'application/json; charset=utf-8').save!

      target = convert_using_file_request('file_type' => "#{namespace}/Strings", 'id' => 'daily.json')

      expect(target['label']).to eq(json)
    end

    it 'supports integer file IDs without coercing strings' do
      integers = Setup::FileDataType.create!(namespace: namespace, name: 'Integer IDs', id_type: 'integer')
      integers.new_from(contents, 'id' => 42, 'contentType' => 'text/csv').save!
      request = { 'file_type' => "#{namespace}/Integer IDs", 'id' => 42 }

      expect(convert_using_file_request(request)['label']).to eq(contents)
      expect { convert_using_file_request(request.merge('id' => '42')) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /file ID/)
    end

    it 'enforces OAuth resource scope' do
      previous_scope = Cenit::OauthScope.current
      Cenit::OauthScope.current = read_scope_for(source_type)

      expect { convert_using_file_request(query) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
      expect(target_type.records_model.count).to eq(0)
    ensure
      Cenit::OauthScope.current = previous_scope
    end

    it 'enforces read conditions on the file record' do
      request = query
      converter
      read_policy = Class.new { include CanCan::Ability }.new
      read_policy.can(:read, Setup::FileDataType)
      read_policy.can(:read, Mongoff::Model, filename: 'other.csv')
      allow(Ability).to receive(:new).with(User.current).and_return(read_policy)

      expect { convert_using_file_request(request) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
      expect(target_type.records_model.count).to eq(0)
    end

    it 'requires read permission on the file type' do
      request = query
      converter
      read_policy = Class.new { include CanCan::Ability }.new
      read_policy.can(:read, Mongoff::Model)
      allow(Ability).to receive(:new).with(User.current).and_return(read_policy)

      expect { convert_using_file_request(request) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
    end

    it 'does not resolve a file type owned by another tenant' do
      account = Account.new_for_create(owner: User.current, owner_id: User.current.id, name: "#{namespace} file tenant")
      account.save!
      foreign_file = account.switch do
        type = Setup::FileDataType.create!(namespace: namespace, name: 'Foreign Statement')
        type.new_from(contents, 'contentType' => 'text/csv').tap(&:save!)
      end

      expect { convert_using_file_request('file_type' => "#{namespace}/Foreign Statement", 'id' => foreign_file.id.to_s) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
      expect(target_type.records_model.count).to eq(0)
    end

    it 'rejects structured IDs rather than treating them as database selectors' do
      expect { convert_using_file_request(query.merge('id' => { '$ne' => '' })) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /file ID/)
      expect(target_type.records_model.count).to eq(0)
    end

    it 'rejects unsupported media types and oversized or non-text content' do
      rejected = [
        ['binary', 'application/octet-stream', /CSV or JSON/],
        ['a' * (Cenit::IsolatedRubyDataTypes::MAX_FILE_BYTES + 1), 'text/csv', /too large/],
        ["\xFF".b, 'text/csv', /UTF-8 text/]
      ]
      rejected.each do |content, mime, error|
        record = file_type.new_from(content, 'contentType' => mime)
        record.save!
        expect { convert_using_file_request('file_type' => "#{namespace}/Statements", 'id' => record.id.to_s) }
          .to raise_error(Cenit::IsolatedRubyRunner::Error, error)
      end
      expect(target_type.records_model.count).to eq(0)
    end
  end

  context 'with tenant-scoped algorithm grants' do
    let(:suffix_algorithm) do
      Setup::Algorithm.create!(
        namespace: namespace, name: "sandbox_suffix_#{SecureRandom.hex(4)}", language: :ruby,
        code: 'value.upcase + suffix',
        parameters_attributes: [{ name: 'value' }, { name: 'suffix', required: false, default: '!' }]
      )
    end
    let(:format_algorithm) do
      Setup::Algorithm.create!(
        namespace: namespace, name: "sandbox_format_#{SecureRandom.hex(4)}", language: :ruby,
        code: "#{suffix_algorithm.name}(value)", parameters_attributes: [{ name: 'value' }]
      )
    end

    def configure_algorithm_grants(grants)
      scope = "#{Tenant.current.id}/#{converter.id}"
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('CENIT_RUBY_SANDBOX_ALGORITHMS')
        .and_return(JSON.generate(scope => grants))
    end

    it 'only exports saved links to independently granted algorithms' do
      configure_algorithm_grants('format' => format_algorithm.id.to_s)
      definitions = Cenit::IsolatedRubyAlgorithms.for_converter(converter)
      expect(definitions.fetch('format').fetch(:links)).to be_empty

      configure_algorithm_grants('format' => format_algorithm.id.to_s, 'suffix' => suffix_algorithm.id.to_s)
      definitions = Cenit::IsolatedRubyAlgorithms.for_converter(converter)
      expect(definitions.fetch('format').fetch(:links)).to eq(suffix_algorithm.name => 'suffix')
    end

    it 'rejects an algorithm belonging to another tenant' do
      account = Account.new_for_create(owner: User.current, owner_id: User.current.id,
                                       name: "#{namespace} algorithm tenant")
      account.save!
      foreign = account.switch do
        Setup::Algorithm.create!(namespace: namespace, name: 'foreign_algorithm', language: :ruby, code: "'foreign'")
      end
      configure_algorithm_grants('foreign' => foreign.id.to_s)
      expect { converter.run(object: source) }.to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
      expect(target_type.records_model.count).to eq(0)
    end

    it 'rejects non-Ruby algorithms' do
      other = Setup::Algorithm.create!(namespace: namespace, name: 'javascript_algorithm', language: :javascript,
                                       code: 'return "javascript";')
      configure_algorithm_grants('foreign_language' => other.id.to_s)
      expect { converter.run(object: source) }.to raise_error(Cenit::IsolatedRubyRunner::Error, /must use Ruby/)
    end

    it 'persists a result from nested authorized calls in the real sandbox', if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] do
      configure_algorithm_grants('format' => format_algorithm.id.to_s, 'suffix' => suffix_algorithm.id.to_s)
      converter.update!(code: "{ label: call_algorithm('format', source.fetch('name')) }")

      target = converter.run(object: source)

      expect(target_type.records_model.where(id: target.id).first['label']).to eq('CENIT!')
    end
  end

  context 'with a tenant-scoped lookup grant' do
    let(:catalog) do
      Setup::JsonDataType.create!(namespace: namespace, name: 'Catalog', schema: {
        type: 'object',
        properties: {
          key: { type: 'string' },
          description: { type: 'string' },
          internal_note: { type: 'string' }
        }
      })
    end
    let(:grant) { { 'data_type_id' => catalog.id.to_s, 'key' => 'key', 'fields' => ['description'] } }
    let(:foreign_catalog) do
      schema = catalog.schema
      foreign_account = Account.new_for_create(owner: User.current, owner_id: User.current.id,
                                               name: "#{namespace} foreign tenant")
      foreign_account.save!
      foreign_account.switch do
        Setup::JsonDataType.create!(namespace: namespace, name: 'Foreign Catalog', schema: schema).tap do |data_type|
          expect(data_type.records_model.new('key' => 'Cenit', 'description' => 'Foreign result').save).to be(true)
        end
      end
    end

    before do
      scope = "#{Tenant.current.id}/#{converter.id}"
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('CENIT_RUBY_SANDBOX_LOOKUPS')
        .and_return(JSON.generate(scope => grant))
    end

    it 'returns only configured fields and uses literal keys' do
      expect(catalog.records_model.new('key' => 'Cenit', 'description' => 'Catalog result',
                                       'internal_note' => 'private').save).to be(true)
      lookup = Cenit::IsolatedRubyLookup.for_converter(converter)

      expect(lookup.call('Cenit')).to eq('description' => 'Catalog result')
      expect(lookup.call('cenit')).to be_nil
      expect(lookup.call('$ne')).to be_nil
      expect { lookup.call('$ne' => '') }.to raise_error(Cenit::IsolatedRubyRunner::Error, /string key/)
    end

    it 'rejects a data type belonging to another tenant' do
      scope = "#{Tenant.current.id}/#{converter.id}"
      allow(ENV).to receive(:[]).with('CENIT_RUBY_SANDBOX_LOOKUPS')
        .and_return(JSON.generate(scope => grant.merge('data_type_id' => foreign_catalog.id.to_s)))

      expect { Cenit::IsolatedRubyLookup.for_converter(converter) }
        .to raise_error(Cenit::IsolatedRubyRunner::Error, /not authorized/)
    end

    it 'persists an enriched result from the real network-isolated container', if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] do
      expect(catalog.records_model.new('key' => 'Cenit', 'description' => 'Catalog result').save).to be(true)
      converter.update!(code: <<~RUBY)
        require 'ipaddr'
        require 'socket'
        addresses = Socket.getifaddrs.filter_map { |interface| interface.addr.ip_address if interface.addr&.ip? }
        raise 'Unexpected network access' if addresses.empty? || addresses.any? { |ip| !IPAddr.new(ip).loopback? }

        { label: lookup(source.fetch('name')).fetch('description') }
      RUBY

      target = converter.run(object: source)

      expect(target_type.records_model.where(id: target.id).first['label']).to eq('Catalog result')
    end

    context 'when running a flow against a reachable network probe',
            if: ENV['CENIT_RUBY_SANDBOX_IMAGE'] && ENV['CENIT_RUBY_SANDBOX_TEST_ENDPOINT'] do
      it 'saves the authorized enrichment, blocks network access, and rejects a foreign grant' do
        address, port = ENV.fetch('CENIT_RUBY_SANDBOX_TEST_ENDPOINT').split(':', 2)
        address = IPAddr.new(address).to_s
        port = Integer(port, 10)
        code = <<~RUBY
          require 'ipaddr'
          require 'socket'

          addresses = Socket.getifaddrs.filter_map do |interface|
            interface.addr.ip_address if interface.addr&.ip?
          end
          raise 'Unexpected network interface' if addresses.empty? || addresses.any? { |ip| !IPAddr.new(ip).loopback? }
          begin
            Socket.tcp(#{address.inspect}, #{port}, connect_timeout: 1) { raise 'Unexpected network access' }
          rescue Errno::ENETUNREACH, Errno::EHOSTUNREACH, Errno::ETIMEDOUT
            # The external TCP control must be unreachable from the sandbox.
          end

          entry = lookup(source.fetch('name'))
          raise 'Unexpected lookup fields' if entry && entry.keys != ['description']
          { label: entry ? entry.fetch('description') : '' }
        RUBY
        expect(catalog.records_model.new('key' => 'Cenit', 'description' => 'Catalog result',
                                         'internal_note' => 'private').save).to be(true)
        converter.update!(code: code)
        flow = Setup::Flow.create!(namespace: namespace, name: 'convert_records', translator: converter, active: true)
        expect(source.save).to be(true)
        missing_source = source_type.records_model.new('name' => 'missing')
        expect(missing_source.save).to be(true)

        run_flow = lambda do |record|
          execution = flow.process(source_id: record.id.to_s, asynchronous: true)
          task_token = TaskToken.where(task_id: execution.task.id).first
          Cenit::Rabbit.process_message(task_token.token)
          execution.reload
        end

        expect(run_flow.call(source).status).to eq(:completed)
        expect(target_type.records_model.all.map { |record| record['label'] }).to eq(['Catalog result'])

        invalid_execution = run_flow.call(missing_source)
        expect(invalid_execution.task.notifications.map(&:message))
          .to include(a_string_matching(/Error translating record.*label/i))
        expect(target_type.records_model.count).to eq(1)

        scope = "#{Tenant.current.id}/#{converter.id}"
        allow(ENV).to receive(:[]).with('CENIT_RUBY_SANDBOX_LOOKUPS')
          .and_return(JSON.generate(scope => grant.merge('data_type_id' => foreign_catalog.id.to_s)))
        foreign_execution = run_flow.call(source)
        expect(foreign_execution.task.notifications.map(&:message))
          .to include(a_string_matching(/Error translating record.*lookup data type is not authorized/i))
        expect(target_type.records_model.all.map { |record| record['label'] }).to eq(['Catalog result'])
      end
    end
  end
end
