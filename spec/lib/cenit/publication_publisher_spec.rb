require 'rails_helper'

RSpec.describe Cenit::PublicationPublisher do
  let(:destination) do
    host = "integration-#{SecureRandom.hex(6)}.example.test"
    Setup::PublicationDestination.create!(
      namespace: 'Publication tests', name: SecureRandom.hex(8),
      write_url: "https://#{host}/record", read_url: "https://#{host}/receipt",
      write_method: 'POST', idempotency_header: idempotency_header
    )
  end
  let(:idempotency_header) { nil }
  let(:transport) { instance_double(Cenit::PublicationHttp) }
  let(:publisher) { described_class.new(destination) }
  let(:projection) { { 'revision' => 3, 'data' => { 'priority' => 'high', 'note' => 'Changed' } } }
  let(:journal) { Setup::Publication.where(destination: destination.address) }

  before { allow(Cenit::PublicationHttp).to receive(:new).with(destination).and_return(transport) }

  it 'reconciles a lost response and records an older revision without repeating the write' do
    receipt = { 'revision' => 0, 'reference' => 'record-7' }
    allow(transport).to receive(:read) { [receipt, {}] }
    expect(transport).to receive(:write).once do |published, _remote, _key|
      receipt = published.slice('revision', 'fingerprint').merge('reference' => 'record-7')
      raise EOFError, 'Response was lost after applying the write'
    end

    expect { publisher.publish(projection) }.to raise_error(EOFError)
    expect(journal.first).to have_attributes(status: 'pending', attempts: 1)

    expect(publisher.publish(projection.merge('data' => projection.fetch('data').to_a.reverse.to_h))).to eq(:duplicate)
    expect(publisher.publish(projection.merge('revision' => 2))).to eq(:stale)
    expect { publisher.publish(projection.merge('data' => {})) }.to raise_error(described_class::Error, /Conflicting/)
    expect(journal.asc(:revision).map { |row| [row.revision, row.status, row.attempts, row.reconciled, row.remote_reference] }).to eq([
      [2, 'stale', 0, false, 'record-7'], [3, 'published', 1, true, 'record-7']
    ])
  end

  it 'avoids repeating an unconfirmed write without an idempotency contract' do
    allow(transport).to receive(:read).and_return([{ 'revision' => 0 }, {}])
    expect(transport).to receive(:write).once.and_raise(EOFError)

    expect { publisher.publish(projection) }.to raise_error(EOFError)
    expect { publisher.publish(projection) }.to raise_error(described_class::Error, /awaiting remote confirmation/)
    expect(journal.first).to have_attributes(status: 'pending', attempts: 1)
  end

  context 'when a destination supports an idempotency key' do
    let(:idempotency_header) { 'Idempotency-Key' }

    it 'uses the same key on each attempt and confirms the result through the read endpoint' do
      receipt = { 'revision' => 0 }
      keys = []
      allow(transport).to receive(:read) { [receipt, {}] }
      expect(transport).to receive(:write).twice do |published, _remote, key|
        keys << key
        raise EOFError if keys.one?

        receipt = published.slice('revision', 'fingerprint')
      end

      expect { publisher.publish(projection) }.to raise_error(EOFError)
      expect(publisher.publish(projection)).to eq(:published)
      expect(keys.uniq.size).to eq(1)
      expect(journal.first).to have_attributes(status: 'published', attempts: 2)
    end
  end
end
