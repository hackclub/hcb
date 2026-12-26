# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPosition, type: :model do
  let_it_be(:organizer_position) { create(:organizer_position) }

  it "is valid" do
    expect(organizer_position).to be_valid
  end

  context "missing user" do
    before do
      organizer_position.user = nil
    end

    it "is not valid" do
      expect(organizer_position).to_not be_valid
    end
  end

  context "missing event" do
    before do
      organizer_position.event = nil
    end

    it "is not valid" do
      expect(organizer_position).to_not be_valid
    end
  end

  describe "demoting to reader" do
    it "freezes their cards, crediting whoever changed the role" do
      manager = create(:user)
      card = create(:stripe_card, :with_stripe_id, event: organizer_position.event, stripe_cardholder: create(:stripe_cardholder, user: organizer_position.user), initially_activated: true)
      allow(StripeService::Issuing::Card).to receive(:update)
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "inactive"
        c
      end

      PublicActivity.with_tracking do
        organizer_position.role_changed_by = manager
        organizer_position.update!(role: :reader)
      end

      expect(card.reload).to be_frozen
      expect(PublicActivity::Activity.where(trackable: card).sole).to have_attributes(key: "stripe_card.frozen", owner: manager)
      expect(PublicActivity::Activity.where(trackable: organizer_position).sole).to have_attributes(key: "organizer_position.role_changed", owner: manager)
    end

    it "forgets who changed the role once saved" do
      organizer_position.role_changed_by = create(:user)
      organizer_position.update!(role: :reader)

      expect(organizer_position.role_changed_by).to be_nil
    end
  end

  describe "reimbursement reviewer opt-ins" do
    it "follow the manager role" do
      position = create(:organizer_position, role: :member)

      expect(position.reimbursement_reviewer_opt_ins).to be_empty

      position.update!(role: :manager)

      expect(position.reimbursement_reviewer_opt_ins.reload.map(&:event)).to eq([position.event])

      position.update!(role: :member)

      expect(position.reimbursement_reviewer_opt_ins.reload).to be_empty
    end

    it "are removed along with the position" do
      position = create(:organizer_position, role: :manager)
      opt_in = position.reimbursement_reviewer_opt_ins.sole

      position.destroy!

      expect(position.reload).to be_deleted
      expect(Event::ReimbursementReviewer::OptIn.exists?(opt_in.id)).to be(false)
    end
  end

  describe "#removed_by", versioning: true do
    let_it_be(:position) { create(:organizer_position) }
    let_it_be(:remover) { create(:user) }

    it "is the user whose request soft deleted the position" do
      PaperTrail.request(whodunnit: remover.id) { position.destroy! }

      expect(position.reload.removed_by).to eq(remover)
    end

    it "is nil while the position is active" do
      expect(position.removed_by).to be_nil
    end

    it "is nil when nobody was attributed to the removal" do
      position.destroy!

      expect(position.reload.removed_by).to be_nil
    end
  end

  describe "activity" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    let(:position) { create(:organizer_position, role: :member) }

    it "logs a role change, owned by whoever changed it" do
      manager = create(:user)
      position.role_changed_by = manager
      position.update!(role: :manager)

      activity = PublicActivity::Activity.where(trackable: position).sole
      expect(activity).to have_attributes(key: "organizer_position.role_changed", owner: manager, recipient: position.user, event_id: position.event_id)
      expect(activity.parameters).to eq(from: "member", to: "manager")
    end

    it "falls back to HCB when nobody is credited with a role change" do
      system_user = create(:user, email: User::SYSTEM_USER_EMAIL)
      allow(User).to receive(:system_user).and_return(system_user)

      position.update!(role: :manager)

      expect(PublicActivity::Activity.where(trackable: position).sole).to have_attributes(owner: system_user)
    end

    it "doesn't log other updates" do
      position.update!(sort_index: 3)

      expect(PublicActivity::Activity.where(trackable: position)).to be_empty
    end

    it "logs a removal, owned by whoever removed them" do
      manager = create(:user)
      position.remove!(removed_by: manager)

      expect(position).to be_deleted
      activity = PublicActivity::Activity.where(trackable_type: "OrganizerPosition", trackable_id: position.id).sole
      expect(activity).to have_attributes(key: "organizer_position.destroy", owner: manager, recipient: position.user, event_id: position.event_id)
      expect(activity.reload.trackable).to be_nil
      expect(activity).to be_trackable_is_deletable
    end
  end
end
