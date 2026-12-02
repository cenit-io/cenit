require 'rails_helper'

RSpec.describe 'A read-only tenant member', type: :request do
  it 'reads the record and tenant permission but cannot update it with a write-scoped token' do
    account = Account.current
    namespace = "Read-only #{SecureRandom.hex(4)}"
    reader = User.new(email: "#{SecureRandom.hex(8)}@example.test", password: SecureRandom.hex(24),
                      account: account, member_accounts: [account])
    reader.skip_confirmation!
    reader.save!
    reader.add_role(:read_only, account)

    app = Setup::Application.create!(namespace: namespace, name: 'ReaderToken')
    token = Cenit::OauthAccessToken.for(app.application_id, 'read update digest', reader).fetch(:access_token)
    headers = { 'Authorization' => "Bearer #{token}", 'X-Tenant-Id' => account.id.to_s }
    data_type = Setup::JsonDataType.create!(namespace: namespace, name: 'Source', schema: {
      type: 'object', properties: { 'name' => { 'type' => 'string' } }
    })
    record = data_type.records_model.new(name: 'Original')
    record.save!
    path = "/api/v3/setup/data_type/#{data_type.id}/digest"

    get_json("/api/v3/setup/account/#{account.id}", headers: v3_digest_headers(
      template_options: { viewport: '{id read_only}' }, headers: headers
    ))
    expect(response).to have_http_status(:ok)
    expect(json_response.fetch('read_only')).to be(true)

    get_json(path, headers: headers.merge('X-Record-Id' => record.id.to_s))
    expect(response).to have_http_status(:ok)
    expect(json_response.fetch('name')).to eq('Original')

    post_json(path, params: { id: record.id.to_s, name: 'Changed' }, headers: headers)
    expect(response).to have_http_status(:forbidden)
    expect(json_response.fetch('authorization_context')).to eq('oauth_ability_denied')
    account.switch do
      expect(data_type.records_model.where(id: record.id).first.name).to eq('Original')
    end
  end
end
