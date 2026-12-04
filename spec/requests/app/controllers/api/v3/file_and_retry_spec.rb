require 'rails_helper'
require 'tempfile'

RSpec.describe 'API v3 file transfer and task retry', type: :request, api_v3_requests: true do
  let!(:headers) { v3_auth_headers }
  let!(:tenant) { Account.current }
  let!(:actor) { User.current }

  it 'uploads raw bytes with metadata and only downloads the requested file' do
    namespace = Setup::Namespace.create!(name: "Files#{SecureRandom.hex(4)}")
    file_type = Setup::FileDataType.create!(namespace: namespace.name, name: 'Documents')
    path = "/api/v3/setup/data_type/#{file_type.id}/digest"
    without_read = v3_auth_headers(scope: "create digest")
    bytes = "value\n42\n"
    upload_headers = v3_digest_headers(digest_options: { filename: 'orders.csv' }, headers: headers)
    post "#{path}/upload", params: bytes, headers: upload_headers.merge('Content-Type' => 'text/csv')
    expect_status_in(:ok)
    file = json_response
    expect(file).to include('filename' => 'orders.csv', 'contentType' => 'text/csv', 'length' => bytes.bytesize)

    get "#{path}/download", params: { id: file.fetch('id') }, headers: headers
    expect_status_in(:ok)
    expect(response.body).to eq(bytes)
    expect(response.media_type).to eq('text/csv')
    expect(response.headers.fetch('Content-Disposition')).to include('attachment', 'orders.csv')

    get "#{path}/download", params: { id: file.fetch('id') }, headers: without_read
    expect_status_in(:forbidden)

    get "#{path}/download", headers: headers
    expect_status_in(:bad_request)
    get "#{path}/download", params: { id: BSON::ObjectId.new.to_s }, headers: headers
    expect_status_in(:not_found)
  end

  it 'uses the multipart filename and MIME when options are omitted' do
    namespace = Setup::Namespace.create!(name: "Uploads#{SecureRandom.hex(4)}")
    file_type = Setup::FileDataType.create!(namespace: namespace.name, name: 'Documents')
    Tempfile.create(['contacts', '.csv']) do |file|
      file.write("name\nAna\n")
      file.flush
      uploaded = Rack::Test::UploadedFile.new(file.path, 'text/csv', original_filename: 'contacts.csv')

      post "/api/v3/setup/data_type/#{file_type.id}/digest/upload", params: { file: uploaded }, headers: headers
      expect_status_in(:ok)
      expect(json_response).to include('filename' => 'contacts.csv', 'contentType' => 'text/csv')
    end
  end

  it 'retries a finished task by POST, returning a receipt' do
    task = Setup::Task.create!(status: :completed)
    path = "/api/v3/setup/task/#{task.id}/digest/retry"

    get_json path, headers: headers
    expect_status_in(:not_acceptable)
    post_json path, params: {}, headers: headers
    expect_status_in(:accepted)
    expect(json_response.fetch('task')).to include('id' => task.id.to_s)
  end

  it 'rejects retry of an active task and ingestion task' do
    task = Setup::Task.create!(status: :pending)
    post_json "/api/v3/setup/task/#{task.id}/digest/retry", params: {}, headers: headers
    expect_status_in(:conflict)

    Account.current = tenant
    User.current = actor
    task = Setup::DataIngestionTask.create!(status: :failed)
    post_json "/api/v3/setup/task/#{task.id}/digest/retry", params: {}, headers: headers
    expect_status_in(:conflict)
  end
end
