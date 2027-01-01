# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite::Link do
  let_it_be(:event) { create(:event) }
  let_it_be(:creator) { create(:user) }

  def create_link = described_class.create!(event:, creator:)

  def create_old_link
    create_link.tap { |link| link.update_columns(public_token: nil) }
  end

  it "gives each new link its own random token" do
    first, second = create_link, create_link

    expect([first, second].map(&:public_token)).to all(match(/\A[A-Za-z0-9]{24}\z/))
    expect(first.public_token).not_to eq(second.public_token)
    expect(first.to_param).to eq(first.public_token)
  end

  describe ".find_by_url_token!" do
    it "finds a new link by its token only" do
      link = create_link

      expect(described_class.find_by_url_token!(link.public_token)).to eq(link)
      [link.hashid, link.id.to_s].each do |token|
        expect { described_class.find_by_url_token!(token) }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    it "finds an old link by its hashid before and after it's backfilled" do
      link = create_old_link
      expect(link.to_param).to eq(link.hashid)
      expect(described_class.find_by_url_token!(link.hashid)).to eq(link)

      Maintenance::BackfillOrganizerPositionInviteLinkPublicTokensTask.process(link)

      expect(link.to_param).to eq(link.hashid)
      expect(described_class.find_by_url_token!(link.hashid)).to eq(link)
    end

    it "doesn't match links without a token when the token is missing" do
      create_old_link

      [nil, "", ["x"]].each do |token|
        expect { described_class.find_by_url_token!(token) }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end
end
