# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionsController do
  include SessionSupport

  describe "#destroy" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    it "credits whoever removed a member on their cancelled cards" do
      admin = create(:user, :make_admin)
      member = create(:user)
      event = create(:event)
      organizer_position = create(:organizer_position, user: member, event:)
      card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user: member))
      allow(StripeService::Issuing::Card).to receive(:update)
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "canceled"
        c
      end
      create_session(admin, verified: true)

      delete(:destroy, params: { id: organizer_position.id })

      activity = PublicActivity::Activity.where(trackable: card).sole
      expect(activity).to have_attributes(key: "stripe_card.cancelled", owner: admin, recipient: member, event_id: event.id)
    end
  end
end
