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
    # Keep another manager around so `organizer_position` can be demoted
    before { create(:organizer_position, event: organizer_position.event, role: :manager) }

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
      # Keep another manager around so `position` can be demoted again
      create(:organizer_position, event: position.event, role: :manager)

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

    it "are kept when a manager is promoted to owner" do
      position = create(:organizer_position, role: :manager)

      promote_to_owner(position)

      expect(position.reimbursement_reviewer_opt_ins.reload.map(&:event)).to eq([position.event])
    end
  end

  describe "at least one manager" do
    let(:event) { create(:event) }

    it "prevents demoting the last manager" do
      manager = create(:organizer_position, event:, role: :manager)

      expect(manager.update(role: :member)).to be(false)
      expect(manager.errors[:event]).to include("must have at least one manager")
    end

    it "prevents demoting the last owner" do
      owner = promote_to_owner(create(:organizer_position, event:, role: :manager))

      expect(owner.update(role: :reader)).to be(false)
    end

    it "allows demoting a manager while another manager or owner remains" do
      manager = create(:organizer_position, event:, role: :manager)
      promote_to_owner(create(:organizer_position, event:, role: :manager))

      expect(manager.update(role: :member)).to be(true)
    end

    it "allows demoting a sub-organization's last manager when its parent has a manager" do
      parent = create(:event)
      create(:organizer_position, event: parent, role: :manager)
      manager = create(:organizer_position, event: create(:event, parent:), role: :manager)

      expect(manager.update(role: :member)).to be(true)
    end

    it "prevents demoting a sub-organization's last manager when its parent has none" do
      parent = create(:event)
      create(:organizer_position, event: parent, role: :member)
      manager = create(:organizer_position, event: create(:event, parent:), role: :manager)

      expect(manager.update(role: :member)).to be(false)
    end

    it "allows promoting a member in an organization without managers" do
      member = create(:organizer_position, event:, role: :member)

      expect(member.update(role: :manager)).to be(true)
    end

    it "allows changing roles below manager in an organization without managers" do
      member = create(:organizer_position, event:, role: :member)

      expect(member.update(role: :reader)).to be(true)
    end
  end

  describe "owners' contracts" do
    it "are required to be signed to become an owner" do
      position = create(:organizer_position, role: :manager)

      expect(position.update(role: :owner)).to be(false)
      expect(position.errors[:base]).to include("owners must have an associated signed contract")
    end

    it "aren't checked again once someone is an owner" do
      position = create(:organizer_position, :owner)

      expect(position.update(first_time: false)).to be(true)
    end
  end

  describe "Authz::Membership.role_at_least? for owners" do
    let(:parent) { create(:event) }
    let(:event) { create(:event, parent:) }

    it "treats owners as managers" do
      owner = promote_to_owner(create(:organizer_position, event:, role: :manager))

      expect(Authz::Membership.role_at_least?(owner.user, event, :manager)).to be(true)
      expect(Authz::Membership.role_at_least?(owner.user, event, :owner)).to be(true)
    end

    it "does not treat managers as owners" do
      manager = create(:organizer_position, event:, role: :manager)

      expect(Authz::Membership.role_at_least?(manager.user, event, :owner)).to be(false)
    end

    it "does not inherit ownership from an ancestor" do
      parent_owner = promote_to_owner(create(:organizer_position, event: parent, role: :manager))

      expect(Authz::Membership.role_at_least?(parent_owner.user, event, :manager)).to be(true)
      expect(Authz::Membership.role_at_least?(parent_owner.user, event, :owner)).to be(false)
    end
  end

  def promote_to_owner(position)
    # Contracts add HCB as a party via the system user
    allow(User).to receive(:system_user).and_return(User.find_by(email: User::SYSTEM_USER_EMAIL) || create(:user, email: User::SYSTEM_USER_EMAIL))
    contract = Contract::FiscalSponsorship.create!(contractable: position.organizer_position_invite, include_videos: false)
    contract.update_column(:aasm_state, "signed")
    position.update!(role: :owner, fiscal_sponsorship_contract: contract)
    position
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
end
