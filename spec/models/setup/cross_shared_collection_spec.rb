require 'rails_helper'

RSpec.describe Setup::CrossSharedCollection do
  let(:a) { described_class.new(name: 'First', shared_version: '1.0') }
  let(:b) { described_class.new(name: 'Second', shared_version: '1.0') }
  let(:c) { described_class.new(name: 'Third', shared_version: '1.0') }
  let(:d) { described_class.new(name: 'Fourth', shared_version: '1.0') }

  it 'rejects a direct cycle' do
    allow(a).to receive(:dependencies).and_return([a])

    expect(a.check_dependencies).to be(false)
    expect(a.errors[:dependencies]).to include('with circular reference First-1.0 -> First-1.0')
  end

  it 'rejects a cycle already present in a dependency' do
    allow(a).to receive(:dependencies).and_return([b])
    allow(b).to receive(:dependencies).and_return([c])
    allow(c).to receive(:dependencies).and_return([b])

    expect(a.check_dependencies).to be(false)
    expect(a.errors[:dependencies]).to include('with circular reference First-1.0 -> Second-1.0 -> Third-1.0 -> Second-1.0')
  end

  it 'accepts one dependency reached through two different branches' do
    allow(a).to receive(:dependencies).and_return([b, c])
    allow(b).to receive(:dependencies).and_return([d])
    allow(c).to receive(:dependencies).and_return([d])

    expect(a.check_dependencies).to be(true)
  end
end
