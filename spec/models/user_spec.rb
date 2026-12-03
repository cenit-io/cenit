require 'spec_helper'
require 'net/http'

describe User do

  before :all do
    User.current = default_user
  end

  it 'match the test user' do
    expect(User.current.email).to eq(default_user.email)
  end

  it 'contains the default first user roles' do
    expect(User.current.role_ids).to include(*Role.default_ids(true))
  end

  describe '#picture_url' do
    let(:user) { User.new(email: 'Avatar@Example.test') }

    it 'generates a local fallback without an HTTP request' do
      expect(Net::HTTP).not_to receive(:new)

      expect(user.picture_url(80)).to eq(Identicon.data_url_for('avatar@example.test', 80))
    end

    it 'preserves a configured picture URL' do
      user.picture_url = 'https://example.test/avatar.png'

      expect(user.picture_url).to eq('https://example.test/avatar.png')
    end
  end
end
