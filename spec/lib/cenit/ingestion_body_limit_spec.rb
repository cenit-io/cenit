require 'rails_helper'

RSpec.describe Cenit::IngestionBodyLimit do
  let(:app) { double('downstream Rack app') }
  let(:middleware) { described_class.new(app) }
  let(:input) { instance_double(StringIO) }
  let(:env) do
    {
      'REQUEST_METHOD' => 'POST',
      'PATH_INFO' => '/api/v3/setup/data_type/example/digest/ingest',
      'HTTP_ORIGIN' => 'https://console.example.test',
      'rack.input' => input
    }
  end

  it 'rejects an oversized declared length without reading the stream' do
    env['CONTENT_LENGTH'] = (described_class::MAX_BYTES + 1).to_s
    expect(input).not_to receive(:read)
    expect(app).not_to receive(:call)
    expect(middleware.call(env).first).to eq(413)
  end

  it 'reads a chunked body only up to the limit plus one byte' do
    env['HTTP_TRANSFER_ENCODING'] = 'chunked'
    bound = described_class::MAX_BYTES + 1
    expect(input).to receive(:read).with(bound).once.and_return('x' * bound)
    expect(app).not_to receive(:call)
    expect(middleware.call(env).first).to eq(413)
  end
end
