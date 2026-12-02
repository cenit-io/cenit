require 'rails_helper'

RSpec.describe Cenit::GithubIssuePublisher do
  let(:destination) do
    Setup::GithubIssueDestination.create!(
      namespace: 'Publication tests',
      name: SecureRandom.hex(8),
      repository: "cenit-io/test-#{SecureRandom.hex(8)}",
      issue_number: 7,
      label_prefix: 'priority:'
    )
  end
  let(:publisher) { described_class.new(destination) }
  let(:projection) { { 'revision' => 3, 'body' => 'SLA: 24 hours', 'labels' => ['priority:high'] } }

  it 'reconciles a lost response and discards late revisions with a single PATCH' do
    issue = {
      'id' => 125, 'number' => 7, 'body' => 'Existing issue notes',
      'labels' => [{ 'name' => 'documentation' }, { 'name' => 'priority:normal' }]
    }
    allow(publisher).to receive(:request_issue).with(Net::HTTP::Get) { issue }
    expect(publisher).to receive(:request_issue).with(Net::HTTP::Patch, hash_including(:body, :labels)).once do |_, update|
      expect(update[:labels]).to eq(%w[documentation priority:high])
      expect(update[:body]).to start_with('Existing issue notes')
      issue = issue.merge('body' => update[:body], 'labels' => update[:labels].map { |label| { 'name' => label } })
      raise EOFError, 'Response was lost after GitHub applied the patch'
    end

    expect { publisher.publish(projection) }.to raise_error(EOFError)
    journal = Setup::GithubIssuePublication.where(destination: destination.address)
    expect(journal.first).to have_attributes(status: 'pending', attempts: 1)

    expect(publisher.publish(projection)).to eq(:duplicate)
    expect(publisher.publish(projection.merge('revision' => 2))).to eq(:stale)
    expect(publisher.publish(projection)).to eq(:duplicate)
    expect(journal.asc(:revision).map { |row| [row.revision, row.status, row.attempts, row.reconciled, row.issue_id] }).to eq([
      [2, 'stale', 0, false, 125],
      [3, 'published', 1, true, 125]
    ])
  end
end
