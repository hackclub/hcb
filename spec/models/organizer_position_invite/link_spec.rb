# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite::Link do
  let_it_be(:event) { create(:event) }
  let_it_be(:creator) { create(:user) }

  def create_link = described_class.create!(event:, creator:)

  def create_old_link(**attrs)
    create_link.tap { |link| link.update_columns(public_token: nil, legacy_url: true, **attrs) }
  end

  it "gives each new link its own random token" do
    first, second = create_link, create_link

    expect([first, second].map(&:public_token)).to all(match(/\A[A-Za-z0-9]{24}\z/))
    expect(first.public_token).not_to eq(second.public_token)
    expect(first.public_id).to eq("ivl_#{first.public_token}")
    expect(first.to_param).to eq(first.public_token)
  end

  describe ".find_by_public_id" do
    it "finds a link by its public ID" do
      link = create_link

      expect(described_class.find_by_public_id(link.public_id)).to eq(link)
    end

    it "returns nil for anything else" do
      link = create_link
      old_link = create_old_link

      [
        nil, "", "ivl", "ivl_", "ivl_unknown", link.id, link.id.to_s, link.hashid, link.public_token,
        "ivl_#{link.id}", "ivl_#{link.hashid}", "org_#{link.public_token}", "#{link.public_id}_x",
        [link.public_id], old_link.public_id, old_link.hashid, "ivl_#{old_link.hashid}"
      ].each do |id|
        expect(described_class.find_by_public_id(id)).to be_nil, "expected #{id.inspect} to find nothing"
      end
    end
  end

  describe ".find_by_url_token!" do
    it "finds a new link by its token only" do
      link = create_link

      expect(described_class.find_by_url_token!(link.public_token)).to eq(link)
      [link.hashid, link.id.to_s, link.public_id].each do |token|
        expect { described_class.find_by_url_token!(token) }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    it "finds an old link by its hashid before and after it's backfilled" do
      link = create_old_link
      expect(link.to_param).to eq(link.hashid)
      expect(described_class.find_by_url_token!(link.hashid)).to eq(link)

      Maintenance::BackfillOrganizerPositionInviteLinkPublicTokensTask.process(link)

      expect(link.to_param).to eq(link.public_token)
      expect(described_class.find_by_url_token!(link.hashid)).to eq(link)
      expect(described_class.find_by_url_token!(link.public_token)).to eq(link)
    end

    it "doesn't match links without a token when the token is missing" do
      create_old_link

      [nil, "", ["x"]].each do |token|
        expect { described_class.find_by_url_token!(token) }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end
end
