require 'rails_helper'

RSpec.describe 'Shared Collections', type: :request, api_v3_requests: true, api_v3_integration: true do
  let(:headers) { v3_auth_headers }
  let(:name) { "shared_#{SecureRandom.hex(5)}" }
  let(:catalog) { '/api/v3/setup/cross_shared_collection' }

  def await_task(model, id, account, status)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    account.switch do
      loop do
        task = model.find(id)
        return task if task.status == status
        if %i[failed broken].include?(task.status) || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          raise "Expected #{model} #{id} to be #{status}, got #{task.status}: #{task.notifications.map(&:message).join('; ')}"
        end
        sleep 0.1
      end
    end
  end

  it 'publishes an owned package, reuses it and requires a reviewed pull' do
    auth = headers
    account = Account.current
    user = User.current
    collection = Setup::Collection.create!(name: name, readme: 'First revision')
    source = "/api/v3/setup/collection/#{collection.id}"

    post_json("#{source}/digest/share", params: { name: name, summary: 'Reusable fixture' }, headers: auth)
    expect_status_in(:accepted)
    await_task(Setup::CollectionSharing, json_response.dig('task', 'id'), account, :completed)
    package = account.switch { Setup::CrossSharedCollection.find_by(name: name) }
    expect(package.owner_id).to eq(user.id)
    expect(package.origin).to eq(:owner)
    expect(package).to be_installed

    package_path = "#{catalog}/#{package.id}"
    get_json(package_path, headers: auth)
    expect_status_in(:ok)
    expect(json_response).to include('name' => name)

    get_json("#{package_path}/digest/reinstall", headers: auth)
    expect_status_in(:not_acceptable)

    post_json("#{package_path}/digest/reinstall", params: {}, headers: auth)
    expect_status_in(:accepted)
    await_task(Setup::SharedCollectionReinstall, json_response.dig('task', 'id'), account, :completed)

    account.switch { collection.update!(readme: 'Second revision') }
    post_json("#{source}/digest/push", params: { shared_collection_id: package.id.to_s }, headers: auth)
    expect_status_in(:accepted)
    await_task(Setup::Push, json_response.dig('task', 'id'), account, :completed)

    post_json("#{package_path}/digest/pull", params: {}, headers: auth)
    expect_status_in(:accepted)
    task_id = json_response.dig('task', 'id')
    task = await_task(Setup::SharedCollectionPull, task_id, account, :paused)
    expect(task.pull_request_hash).to include('shared_collection_name' => name)

    post_json("/api/v3/setup/shared_collection_pull/#{task_id}/digest/pull", params: {}, headers: auth)
    expect_status_in(:accepted)
    await_task(Setup::SharedCollectionPull, task_id, account, :completed)
    account.switch do
      expect(Setup::SharedCollectionPull.find(task_id).pulled_request_hash[:errors]).to be_blank
      expect(Setup::CrossSharedCollection.find(package.id).pull_count).to eq(1)
    end
  end

  it 'does not allow anonymous catalog access' do
    get_json(catalog)
    expect(response.status).to be_in([401, 403])
  end

  it 'does not let a read-only token enqueue publishing' do
    read_only = v3_auth_headers(scope: 'read')
    collection = Setup::Collection.create!(name: name)
    post_json("/api/v3/setup/collection/#{collection.id}/digest/share",
              params: { name: name, summary: 'Denied' }, headers: read_only)
    expect_status_in(:forbidden)
    expect(json_response).to include('error' => 'insufficient_scope')
  end

  it 'keeps private packages out of the catalog for a different owner' do
    auth = headers
    shared = Setup::CrossSharedCollection.create!(name: name, summary: 'Shared fixture', origin: :shared)
    owned = Setup::CrossSharedCollection.create!(name: "#{name}_private", summary: 'Private fixture', owner: User.current)
    other_user = User.create!(email: "#{name}@example.test", password: SecureRandom.hex(10))
    other_account = other_user.account || other_user.accounts.first
    other_auth = other_account.switch do
      User.current = other_user
      app = Setup::Application.create!(namespace: 'Spec', name: "Consumer#{SecureRandom.hex(5)}")
      grant = Cenit::OauthAccessGrant.create!(application_id: app.application_id, scope: 'create read update digest')
      token = Cenit::OauthAccessToken.for(app.application_id, grant.scope, other_user)
      { 'Authorization' => "Bearer #{token.fetch(:access_token)}" }
    end

    get_json("#{catalog}/#{owned.id}", headers: auth)
    expect_status_in(:ok)
    get_json("#{catalog}/#{owned.id}", headers: other_auth)
    expect_status_in(:not_found)
    get_json("#{catalog}/#{shared.id}", headers: other_auth)
    expect_status_in(:ok)
    post_json("#{catalog}/#{shared.id}/digest/reinstall", params: {}, headers: other_auth)
    expect_status_in(:forbidden)
  end

  it 'requires installation parameters before starting the review' do
    auth = headers
    package = Setup::CrossSharedCollection.create!(
      name: name,
      summary: 'Parameterized fixture',
      origin: :shared,
      data: { connections: [{ namespace: name, name: 'Endpoint', url: 'https://original.example.test' }] },
      pull_parameters: [{
        label: 'Endpoint URL',
        properties_locations: [{ property_name: 'url', location: { connections: { name: 'Endpoint' } } }]
      }]
    )
    account = Account.current
    path = "#{catalog}/#{package.id}/digest/pull"

    post_json(path, params: {}, headers: auth)
    expect_status_in(:bad_request)
    expect(json_response.fetch('error')).to include('Endpoint URL')

    parameter = package.pull_parameters.first
    post_json(path, params: { pull_parameters: { parameter.id => 'https://target.example.test' } }, headers: auth)
    expect_status_in(:accepted)
    task = await_task(Setup::SharedCollectionPull, json_response.dig('task', 'id'), account, :paused)
    expect(task.pull_request_hash.dig(:pull_data, :connections).first).to include('url' => 'https://target.example.test')
  end
end
