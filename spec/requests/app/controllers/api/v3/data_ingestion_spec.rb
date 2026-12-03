require 'rails_helper'

RSpec.describe 'API v3 data ingestion', type: :request, api_v3_requests: true, api_v3_integration: true do
  let!(:headers) { v3_auth_headers(headers: { 'Idempotency-Key' => SecureRandom.uuid }) }
  let!(:tenant) { Account.current }
  let!(:actor) { User.current }
  let!(:data_type) do
    namespace = Setup::Namespace.create!(name: "Ingest#{SecureRandom.hex(4)}")
    Setup::JsonDataType.create!(
      namespace: namespace.name, name: 'Contacts',
      schema: {
        type: 'object', properties: { name: { type: 'string' } }, required: ['name']
      }.to_json
    )
  end
  let(:path) { "/api/v3/setup/data_type/#{data_type.id}/digest/ingest" }

  after do
    Setup::DataIngestion.where(tenant_id: tenant.id).delete_all
  end

  def process_ingestion(location)
    Setup::DataIngestion.reconcile
    Cenit::Rabbit.lookup_messages
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    loop do
      get_json location, headers: headers
      expect_status_in(:ok)
      outcome = json_response
      return outcome unless %w[running pending].include?(outcome.fetch('status'))

      raise 'Ingestion did not reach a terminal status' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.1
    end
  end

  it 'returns stable receipts and persists successful entries even when one entry fails' do
    input = { records: [{ name: 'Ana' }, {}, { name: 'Luis' }] }
    post_json path, params: input, headers: headers
    expect_status_in(:accepted)
    receipt = json_response
    location = response.headers.fetch('Location')
    expect(receipt).to include('total' => 3, 'status' => 'pending')

    post_json path, params: input, headers: headers
    expect_status_in(:accepted)
    expect(response.headers.fetch('Location')).to eq(location)
    expect(json_response.fetch('id')).to eq(receipt.fetch('id'))

    post_json path, params: { records: [{ name: 'Different' }] }, headers: headers
    expect_status_in(:conflict)

    outcome = process_ingestion(location)
    expect(outcome).to include('status' => 'completed_with_errors', 'succeeded' => 2, 'failed' => 1)
    expect(outcome.fetch('execution_id')).to be_present
    expect(outcome.fetch('results').map { |item| item.fetch('status') }).to eq(%w[succeeded failed succeeded])

    post_json path, params: input, headers: headers
    expect_status_in(:accepted)
    expect(json_response).to include('status' => 'completed_with_errors', 'id' => receipt.fetch('id'))

    retry_headers = headers.merge('Idempotency-Key' => SecureRandom.uuid)
    post_json path, params: { records: [{ name: 'Corrected' }] }, headers: retry_headers
    expect_status_in(:accepted)
    expect(process_ingestion(response.headers.fetch('Location'))).to include('status' => 'completed')

    Account.current = tenant
    User.current = actor
    expect(data_type.records_model.all.map { |record| record['name'] }).to contain_exactly('Ana', 'Luis', 'Corrected')
  end

  it 'returns a single receipt for simultaneous submissions with the same key' do
    request_headers = headers
    request_path = path
    ready = Queue.new
    start = Queue.new
    clients = Array.new(2) do
      Thread.new do
        session = ActionDispatch::Integration::Session.new(Rails.application)
        ready << true
        start.pop
        session.post(request_path, params: { records: [{ name: 'Concurrent' }] },
                     headers: request_headers, as: :json)
        [session.response.status, session.response.headers.fetch('Location')]
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    outcomes = clients.map(&:value)
    expect(outcomes.map(&:first)).to eq([202, 202])
    expect(outcomes.map(&:last).uniq.size).to eq(1)
    expect(Setup::DataIngestion.where(tenant_id: tenant.id).count).to eq(1)
  end

  it 'keeps one task, execution and delivery while a worker is backlogged' do
    allow(Setup::DelayedMessage).to receive(:for_each_ready)
    post_json path, params: { records: [{ name: 'Queued' }] }, headers: headers
    expect_status_in(:accepted)
    ingestion = Setup::DataIngestion.where(tenant_id: tenant.id).first

    Setup::DataIngestion.reconcile
    task_id = ingestion.reload.execution_id
    expect(task_id).to be_present

    # Revisit the receipt after its dispatch backoff has passed.
    ingestion.set(dispatch_at: 10.minutes.ago)
    Setup::DataIngestion.reconcile

    expect(ingestion.reload).to have_attributes(status: 'pending', execution_id: task_id)
    tenant.switch do
      expect(Setup::DataIngestionTask.where('message.ingestion_id' => ingestion.id).pluck(:id)).to eq([task_id])
      expect(Setup::Execution.where(task_id: task_id).count).to eq(1)
      expect(TaskToken.where(task_id: task_id).count).to eq(1)
      expect(Setup::DelayedMessage.where(id: task_id).count).to eq(1)
    end
  end

  it 'recovers a dispatch interrupted after persisting its queue token' do
    allow(Setup::DelayedMessage).to receive(:for_each_ready)
    fail_once = true
    allow(Setup::DelayedMessage).to receive(:create!).and_wrap_original do |original, attributes|
      if fail_once
        fail_once = false
        raise IOError, 'simulated dispatch interruption'
      end
      original.call(attributes)
    end

    post_json path, params: { records: [{ name: 'Queued' }] }, headers: headers
    expect_status_in(:accepted)
    ingestion = Setup::DataIngestion.where(tenant_id: tenant.id).first
    Setup::DataIngestion.reconcile
    expect(ingestion.reload.execution_id).to be_nil

    ingestion.set(dispatch_at: 10.minutes.ago)
    Setup::DataIngestion.reconcile
    task_id = ingestion.reload.execution_id
    expect(task_id).to be_present
    tenant.switch do
      expect(Setup::DataIngestionTask.where('message.ingestion_id' => ingestion.id).count).to eq(1)
      expect(Setup::Execution.where(task_id: task_id).count).to eq(1)
      expect(Setup::DelayedMessage.where(id: task_id).count).to eq(1)
    end
  end

  it 'rejects an oversized HTTP body before creating a receipt' do
    post path, params: 'x' * (Setup::DataIngestion::MAX_BYTES + 1),
               headers: headers.merge('Content-Type' => 'application/json')

    expect_status_in(413)
    expect(json_response).to include('error' => 'payload_too_large')
    expect(Setup::DataIngestion.where(tenant_id: tenant.id)).to be_empty
  end

  it 'rejects missing keys, invalid payloads, forbidden scopes and oversized batches' do
    post_json path, params: { records: [{}] }, headers: headers.except('Idempotency-Key')
    expect_status_in(:bad_request)
    post_json path, params: { records: Array.new(501) { {} } }, headers: headers
    expect_status_in(:bad_request)
    Account.current = tenant
    User.current = actor
    post_json path, params: { records: [{}] }, headers: v3_auth_headers(scope: 'read').merge(headers.slice('Idempotency-Key'))
    expect_status_in(:forbidden)
    expect(Setup::DataIngestion.where(tenant_id: tenant.id).count).to eq(0)
  end

  it 'rejects XML declarations with a DTD before queueing' do
    post path, params: '<!DOCTYPE Contacts [<!ENTITY text "example">]><Contacts>&text;</Contacts>',
               headers: headers.merge('Content-Type' => 'application/xml')
    expect_status_in(:bad_request)
    expect(Setup::DataIngestion.where(tenant_id: tenant.id).count).to eq(0)
  end

  it 'processes a well formed XML document using the Data Type schema' do
    post path, params: '<Contacts><name>Ana</name></Contacts>',
               headers: headers.merge('Content-Type' => 'application/xml')
    expect_status_in(:accepted)
    result = process_ingestion(response.headers.fetch('Location'))
    expect(result).to include('status' => 'completed', 'succeeded' => 1)
  end

  it 'marks a stale in-flight write for review and does not replay it' do
    post_json path, params: { records: [{ name: 'Ana' }] }, headers: headers
    expect_status_in(:accepted)
    location = response.headers.fetch('Location')

    ingestion = Setup::DataIngestion.where(tenant_id: tenant.id).first
    ingestion.set(status: 'running', claim: SecureRandom.uuid, lease_until: 1.minute.ago, active_position: 0)
    Setup::DataIngestion.reconcile

    get_json location, headers: headers
    expect_status_in(:ok)
    expect(json_response).to include('status' => 'needs_review', 'review_required' => 1)
    expect(json_response.fetch('results')).to contain_exactly(include('position' => 0, 'status' => 'review_required'))

    Account.current = tenant
    User.current = actor
    expect(data_type.records_model.count).to eq(0)
  end

  it 'keeps receipts private to the submitting application and stops a revoked submission' do
    other = v3_auth_headers(scope: 'read digest')
    post_json path, params: { records: [{ name: 'Ana' }] }, headers: headers
    expect_status_in(:accepted)
    location = response.headers.fetch('Location')

    get_json location, headers: other
    expect_status_in(:not_found)

    Account.current = tenant
    User.current = actor
    access_token = Cenit::OauthAccessToken.where(token: headers.fetch('Authorization').split.last).first
    access_token.destroy
    Setup::DataIngestion.reconcile
    result = Setup::DataIngestion.where(tenant_id: tenant.id).first.result
    expect(result).to include(status: 'failed', succeeded: 0, unprocessed: 1)
  end
end
