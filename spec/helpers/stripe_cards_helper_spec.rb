# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardsHelper, type: :helper do
  it "reuses reader access for the same event and viewer, including denials" do
    viewer = build_stubbed(:user)
    other_viewer = build_stubbed(:user)
    event = build_stubbed(:event)
    other_event = build_stubbed(:event)

    allow(helper).to receive(:current_user).and_return(viewer)
    expect(OrganizerPosition).to receive(:role_at_least?).with(viewer, event, :reader).once.and_return(false)
    expect(OrganizerPosition).to receive(:role_at_least?).with(viewer, other_event, :reader).once.and_return(true)
    expect(OrganizerPosition).to receive(:role_at_least?).with(other_viewer, event, :reader).once.and_return(true)

    expect(helper.stripe_card_event_reader?(event)).to be(false)
    expect(helper.stripe_card_event_reader?(event)).to be(false)
    expect(helper.stripe_card_event_reader?(other_event)).to be(true)

    allow(helper).to receive(:current_user).and_return(other_viewer)
    expect(helper.stripe_card_event_reader?(event)).to be(true)
  end
end
