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

    it "logs the removal, owned by whoever removed them" do
      admin = create(:user, :make_admin)
      organizer_position = create(:organizer_position)
      create_session(admin, verified: true)

      delete(:destroy, params: { id: organizer_position.id })

      expect(organizer_position.reload).to be_deleted
      activity = PublicActivity::Activity.find_by!(key: "organizer_position.destroy")
      expect(activity).to have_attributes(trackable_id: organizer_position.id, owner: admin, recipient: organizer_position.user, event_id: organizer_position.event_id)
    end

    it "credits whoever removed a member on the invites they had sent" do
      admin = create(:user, :make_admin)
      organizer_position = create(:organizer_position)
      invite = create(:organizer_position_invite, event: organizer_position.event, sender: organizer_position.user)
      create_session(admin, verified: true)

      delete(:destroy, params: { id: organizer_position.id })

      expect(invite.reload).to be_cancelled
      expect(PublicActivity::Activity.where(trackable: invite, key: "organizer_position_invite.cancelled").sole).to have_attributes(owner: admin, recipient: invite.user)
    end
  end

  describe "#change_position_role" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    it "logs the change, owned by whoever changed it" do
      manager = create(:user)
      event = create(:event, organizers: [manager])
      manager.organizer_positions.find_by!(event:).update!(role: :manager)
      organizer_position = create(:organizer_position, event:, role: :member)
      create_session(manager, verified: true)
      PublicActivity::Activity.delete_all

      post(:change_position_role, params: { id: organizer_position.id, to: "manager" })

      expect(organizer_position.reload).to be_manager
      activity = PublicActivity::Activity.where(trackable: organizer_position).sole
      expect(activity).to have_attributes(key: "organizer_position.role_changed", owner: manager, recipient: organizer_position.user)
      expect(activity.parameters).to eq(from: "member", to: "manager")
    end
  end
end
