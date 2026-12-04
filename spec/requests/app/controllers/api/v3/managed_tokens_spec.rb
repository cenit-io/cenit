require 'rails_helper'

RSpec.describe 'API v3 managed access tokens', type: :request, api_v3_requests: true do
  let!(:headers) { v3_auth_headers }
  let!(:tenant) { Account.current }
  let!(:actor) { User.current }
  let!(:grant) do
    app = Setup::Application.create!(namespace: 'Spec', name: "Managed#{SecureRandom.hex(4)}")
    Cenit::OauthAccessGrant.create!(application_id: app.application_id, scope: 'read')
  end
  let(:path) { "/api/v3/cenit/oauth_access_grant/#{grant.id}/digest" }

  it 'issues, lists metadata, rotates and revokes a finite token' do
    post_json "#{path}/token", params: { note: 'Integration' }, headers: headers
    expect_status_in(:created)
    initial = json_response
    expect(initial).to include('expires_in' => 30.days.to_i, 'token_type' => 'Bearer')
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(initial.fetch('access_token')).to be_present

    get_json "#{path}/tokens", headers: headers
    expect_status_in(:ok)
    expect(json_response).to contain_exactly(include('id' => initial.fetch('id'), 'note' => 'Integration'))
    expect(response.body).not_to include(initial.fetch('access_token'))

    post_json "#{path}/token", params: { rotates_id: initial.fetch('id'), token_span: 60 }, headers: headers
    expect_status_in(:created)
    replacement = json_response
    get_json '/api/v3/setup/user/me', headers: { 'Authorization' => "Bearer #{initial.fetch('access_token')}" }
    expect_status_in(:unauthorized)
    get_json '/api/v3/setup/user/me', headers: { 'Authorization' => "Bearer #{replacement.fetch('access_token')}" }
    expect_status_in(:ok)

    delete "#{path}/token?id=#{replacement.fetch('id')}", headers: headers
    expect_status_in(:no_content)
    get_json '/api/v3/setup/user/me', headers: { 'Authorization' => "Bearer #{replacement.fetch('access_token')}" }
    expect_status_in(:unauthorized)
  end

  it 'rejects managed tokens without an expiration' do
    post_json "#{path}/token", params: { token_span: 0 }, headers: headers
    expect_status_in(:unprocessable_entity)
  end
end
