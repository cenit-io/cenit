require 'rails_helper'

RSpec.describe 'Ruby HTTP actions', type: :request do
  let(:namespace) { "ruby_action_#{SecureRandom.hex(6)}" }
  let(:account) { User.current.account }
  let(:headers) do
    { 'X-Tenant-Access-Key' => account[:key], 'X-Tenant-Access-Token' => account[:token] }
  end
  let(:algorithm) do
    Setup::Algorithm.create!(namespace: namespace, name: 'http_response', language: :ruby,
                             parameters: [{ name: 'request' }], code: 'request.fetch("path")')
  end
  let(:application) do
    Setup::Namespace.create!(name: namespace)
    Setup::Application.create!(namespace: namespace, name: 'Ruby actions',
                               actions_attributes: [{ method: :post, path: '/proof/:label', algorithm_id: algorithm.id }])
  end

  it 'delegates the saved Ruby action and encodes a scalar as JSON' do
    allow(Cenit::IsolatedRubyRunner).to receive(:run).and_raise('API must not use the sandbox directly')
    allow(Setup::RubyActionExecution).to receive(:request).and_return('ruby response')

    post "/app/#{application.slug_id}/proof/cenit", headers: headers

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)).to eq('ruby response')
    expect(Setup::RubyActionExecution).to have_received(:request).with(
      algorithm, [hash_including('path_params' => { label: 'cenit' })]
    )
  end

  it 'returns a gateway timeout on an expired worker response' do
    allow(Setup::RubyActionExecution).to receive(:request)
      .and_raise(Setup::RubyActionExecution::TimedOut, 'Ruby action worker did not respond in time')

    post "/app/#{application.slug_id}/proof/cenit", headers: headers

    expect(response).to have_http_status(:gateway_timeout)
  end
end
