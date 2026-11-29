require 'rails_helper'

RSpec.describe Api::V3::ApiController,
               type: :request,
               api_v3_integration: true,
               api_v3_requests: true do
  let(:auth_headers) { v3_auth_headers }
  let(:read_only_headers) { v3_auth_headers(scope: 'read') }
  let(:record_headers) do
    v3_digest_headers(template_options: { viewport: '{id name email}', include_id: true }, headers: auth_headers)
  end
  let(:suffix) { SecureRandom.hex(4) }
  let(:namespace_name) { "E2E_API_CRUD_#{suffix}" }

  def create_contact_resource
    namespace = create_v3_resource!('/api/v3/setup/namespace', params: { name: namespace_name },
                                    headers: auth_headers, viewport: '{id name slug}')
    data_type = create_v3_resource!('/api/v3/setup/json_data_type', params: {
      namespace: namespace_name,
      name: "Contact#{suffix}",
      schema: { type: 'object', properties: { name: { type: 'string' }, email: { type: 'string' } } }
    }, headers: auth_headers, viewport: '{id name slug}')
    "/api/v3/#{namespace.fetch('slug')}/#{data_type.fetch('slug')}"
  end

  it 'creates, lists, fetches, updates and deletes the same dynamic record over HTTP' do
    path = create_contact_resource
    name = "John #{suffix}"
    email = "john-#{suffix}@cenit.io"
    created = create_v3_resource!(path, params: { name: name, email: email },
                                  headers: auth_headers, viewport: '{id name email}')
    id = created.fetch('id')
    expect(created).to include('name' => name, 'email' => email)

    get_json(path, params: { name: name, limit: 1, page: 1 }, headers: record_headers)
    expect_status_in(:ok)
    expect(json_response.fetch('current_page')).to eq(1)
    expect(json_response.fetch('items')).to contain_exactly(a_hash_including('id' => id, 'name' => name))

    item_path = "#{path}/#{id}"
    get_json(item_path, headers: record_headers)
    expect_status_in(:ok)
    expect(json_response).to include('id' => id, 'name' => name, 'email' => email)

    updated_name = "John Updated #{suffix}"
    post_json(item_path, params: { name: updated_name }, headers: auth_headers)
    expect_status_in(:ok, :no_content)

    get_json(item_path, headers: record_headers)
    expect_status_in(:ok)
    expect(json_response).to include('id' => id, 'name' => updated_name, 'email' => email)

    delete_json(item_path, headers: auth_headers)
    expect_status_in(:ok, :no_content)
    get_json(item_path, headers: auth_headers)
    expect_status_in(:not_found)
  end

  it 'returns not found for unknown model and unknown id' do
    get_json('/api/v3/setup/not_a_real_model', headers: auth_headers)
    expect_status_in(:not_found)

    get_json('/api/v3/setup/json_data_type/000000000000000000000000', headers: auth_headers)
    expect_status_in(:not_found)
  end

  it 'rejects a write with a read-only token without creating a record' do
    restricted_headers = read_only_headers
    path = create_contact_resource
    name = "Read-only #{suffix}"
    post_json(path, params: { name: name }, headers: restricted_headers)
    expect_status_in(:forbidden)
    expect(json_response.fetch('error')).to eq('insufficient_scope')

    get_json(path, params: { name: name }, headers: auth_headers)
    expect_status_in(:ok)
    expect(json_response.fetch('items')).to be_empty
  end

  it 'supports /me resolution for setup user' do
    get_json('/api/v3/setup/user/me', headers: read_only_headers)
    expect_status_in(:ok)
    expect(json_response.fetch('id')).to be_present
    expect(json_response.fetch('email')).to be_present
  end
end
