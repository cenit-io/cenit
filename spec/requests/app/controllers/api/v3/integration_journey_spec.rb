require 'rails_helper'

RSpec.describe Api::V3::ApiController,
               type: :request,
               api_v3_integration: true,
               api_journey: true do
  let(:headers) { v3_auth_headers }
  let(:suffix) { SecureRandom.hex(6) }
  let(:namespace_name) { "e2e_api_journey_#{suffix}" }
  let(:fixtures) { [] }

  def create_resource(path, params, viewport: '{id name}')
    body = create_v3_resource!(path, params: params, headers: headers, viewport: viewport)
    fixtures << "#{path}/#{body.fetch('id')}"
    expect(body.fetch('name')).to eq(params.fetch(:name))
    body
  end

  def reference(record, type)
    { id: record.fetch('id'), _reference: true, _type: type }
  end

  def wait_for_completion(execution_id, task_id)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    loop do
      get_json("/api/v3/setup/execution/#{execution_id}", headers: v3_digest_headers(
        template_options: { viewport: '{id status task {id}}', include_id: true },
        headers: headers
      ))
      expect_status_in(:ok)
      execution = json_response
      expect(execution.fetch('id')).to eq(execution_id)
      expect(execution.dig('task', 'id')).to eq(task_id)
      status = execution.fetch('status')
      return if status == 'completed'

      unless %w[pending running retrying].include?(status) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        raise "Flow execution #{execution_id} (task #{task_id}) did not complete; last status: #{status.inspect}"
      end

      sleep 0.2
    end
  end

  after do |example|
    # Do not mask the original failure. The suite drops its disposable database.
    unless example.exception
      fixtures.reverse_each do |path|
        delete_json(path, headers: headers)
        expect_status_in(:ok, :no_content)
      end
    end
  end

  it 'creates the integration via HTTP and waits for the exact Flow execution to complete' do
    namespace = create_resource('/api/v3/setup/namespace', { name: namespace_name }, viewport: '{id name slug}')
    data_type = create_resource('/api/v3/setup/json_data_type', {
      namespace: namespace_name, name: "Lead#{suffix}",
      schema: { type: 'object', properties: { name: { type: 'string' }, email: { type: 'string' } } }
    }, viewport: '{id name slug}')
    template = create_resource('/api/v3/setup/liquid_template', {
      namespace: namespace_name, name: "LeadTemplate#{suffix}",
      source_data_type: reference(data_type, 'Setup::JsonDataType'), code: '{{ name }}'
    })
    webhook = create_resource('/api/v3/setup/plain_webhook', {
      namespace: namespace_name, name: "LeadWebhook#{suffix}", path: "/e2e/#{suffix}", method: 'post'
    })
    flow = create_resource('/api/v3/setup/flow', {
      namespace: namespace_name, name: "LeadFlow#{suffix}", active: true,
      translator: reference(template, 'Setup::LiquidTemplate'),
      webhook: reference(webhook, 'Setup::PlainWebhook')
    })
    record_path = "/api/v3/#{namespace.fetch('slug')}/#{data_type.fetch('slug')}"
    record_name = "Lead Record #{suffix}"
    record_id = create_resource(record_path, { name: record_name, email: "lead-#{suffix}@cenit.io" }).fetch('id')

    get_json("#{record_path}/#{record_id}", headers: headers)
    expect_status_in(:ok)
    expect(json_response).to include('id' => record_id, 'name' => record_name)

    post_json("/api/v3/setup/flow/#{flow.fetch('id')}/digest", params: {
      data_type_id: data_type.fetch('id'), selector: { _id: { '$in' => [record_id] } }
    }, headers: headers)
    expect_status_in(:ok, :accepted)
    receipt = json_response
    execution_id = receipt.fetch('id')
    task_id = receipt.fetch('task_id')
    expect(execution_id).to be_present
    expect(task_id).to be_present
    expect(receipt.fetch('task')).to include('id' => task_id, '_type' => 'Setup::FlowExecution')
    wait_for_completion(execution_id, task_id)
  end
end
