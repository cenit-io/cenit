require 'rails_helper'

RSpec.describe Cenit::PublicationHttp do
  let(:destination) do
    Setup::PublicationDestination.new(
      namespace: 'Publication tests', name: 'Configurable transport',
      write_url: 'https://integration.example.test/resource', read_url: 'https://integration.example.test/metadata',
      write_method: 'PATCH',
      read_template: '{"revision":{{ remote.version }},"fingerprint":{{ remote.digest | json }},"reference":{{ remote.ref | json }}}',
      write_template: '{"body":{{ publication.data | json }},"prior":{{ remote.ref | json }},"digest":{{ publication.fingerprint | json }}}'
    )
  end

  it 'uses configured URLs, methods and mappings without a provider format' do
    transport = described_class.new(destination)
    fingerprint = 'a' * 64
    remote = { 'version' => 3, 'digest' => fingerprint, 'ref' => 'record' }

    expect(transport).to receive(:request).with(Net::HTTP::Get, URI(destination.read_url)).and_return(JSON.generate(remote))
    receipt, state = transport.read
    expect(receipt).to eq('revision' => 3, 'fingerprint' => fingerprint, 'reference' => 'record')

    publication = { 'revision' => 4, 'data' => %("quoted"), 'fingerprint' => fingerprint }
    expect(transport).to receive(:request).with(Net::HTTP::Patch, URI(destination.write_url),
                                                JSON.generate(body: %("quoted"), prior: 'record', digest: fingerprint), 'key')
    transport.write(publication, state, 'key')
  end

  it 'rejects different origins and authentication headers used as idempotency headers' do
    destination.read_url = 'https://other.example.test/metadata'
    destination.idempotency_header = 'Authorization'

    expect(destination).not_to be_valid
    expect(destination.errors[:read_url]).to be_present
    expect(destination.errors[:idempotency_header]).to be_present
  end
end
