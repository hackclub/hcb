# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillOrganizerPositionInviteLinkPublicTokensTask do
  it "gives every link without a token its own, and leaves the rest alone" do
    event = create(:event)
    creator = create(:user)
    old_links = Array.new(2) { event.organizer_position_invite_links.create!(creator:) }
    old_links.each { |link| link.update_columns(public_token: nil, legacy_url: true) }
    new_link = event.organizer_position_invite_links.create!(creator:)

    expect(described_class.collection).to match_array(old_links)

    expect { described_class.collection.each { |link| described_class.process(link) } }
      .not_to(change { new_link.reload.public_token })

    expect(described_class.collection).to be_empty
    expect(old_links.map { |link| link.reload.public_token }).to all(match(/\A[A-Za-z0-9]{24}\z/))
    expect(old_links.map(&:public_token).uniq.size).to eq(2)
  end
end
