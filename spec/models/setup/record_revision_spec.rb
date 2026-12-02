require 'rails_helper'

RSpec.describe 'Managed JSON record revisions' do
  let(:data_type) do
    Setup::JsonDataType.create!(namespace: "Revisions #{SecureRandom.hex(4)}", name: 'Record', schema: {
      type: 'object',
      'x-cenit-revisions' => true,
      properties: { 'name' => { 'type' => 'string', 'minLength' => 1 } },
      required: ['name']
    })
  end
  let(:records) { data_type.records_model }

  it 'discards client-supplied revisions and rejects stale writes without overwriting the winner' do
    record = records.new(name: 'First', revision: 999)
    record.save!
    expect(record.revision).to eq(1)

    stale = records.where(id: record.id).first
    record.assign_attributes(name: 'Current', revision: 999)
    record.save!
    expect(record.revision).to eq(2)

    stale.name = 'Stale'
    expect(stale.save).to be(false)
    expect(stale.errors.full_messages.join(' ')).to include('Record revision changed')
    expect(records.where(id: record.id).first).to have_attributes(revision: 2, name: 'Current')
  end

  it 'assigns the first revision when an existing document is saved' do
    id = records.collection.insert_one(name: 'Existing').inserted_id
    record = records.where(id: id).first
    expect(record.revision).to be_nil

    record.save!

    expect(records.where(id: id).first).to have_attributes(revision: 1, name: 'Existing')
  end
end
