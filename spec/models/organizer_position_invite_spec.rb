# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite, type: :model do
  it "is valid" do
    organizer_position_invite = create(:organizer_position_invite)
    expect(organizer_position_invite).to be_valid
    expect(organizer_position_invite).to_not be_accepted
    expect(organizer_position_invite).to_not be_rejected
    expect(organizer_position_invite).to_not be_cancelled
  end

  context "missing sender" do
    it "is not valid" do
      organizer_position_invite = create(:organizer_position_invite)
      organizer_position_invite.sender = nil

      expect(organizer_position_invite).to_not be_valid
    end
  end

  context "missing event" do
    it "is not valid" do
      organizer_position_invite = create(:organizer_position_invite)
      organizer_position_invite.event = nil

      expect(organizer_position_invite).to_not be_valid
    end
  end

  context "has user" do
    it "returns user" do
      user = create(:user)
      organizer_position_invite = create(:organizer_position_invite, user:)

      expect(organizer_position_invite.user).to eq(user)
    end
  end

  context "sent to self" do
    it "auto-accepts invite" do
      invite = create(:organizer_position_invite, :sent_to_self)
      expect(invite).to be_accepted
    end
  end

  describe "contract signing" do
    let_it_be(:invite) { create(:organizer_position_invite, is_signee: true) }
    let(:contract) do
      Contract::FiscalSponsorship.create!(contractable: invite, external_service: :manual).tap do |contract|
        contract.parties.create!(user: invite.user, role: :signee)
        contract.parties.create!(external_email: "parent@example.com", role: :cosigner)
        contract.mark_sent!
      end
    end

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    def sign_as(role)
      contract.parties.detect { |party| party.role == role.to_s }.mark_signed!
    end

    it "auto-accepts only after the signee, cosigner, and HCB have signed" do
      sign_as(:signee)
      expect(invite.reload).not_to be_accepted

      sign_as(:cosigner)
      expect(invite.reload).not_to be_accepted

      expect { sign_as(:hcb) }.to change(OrganizerPosition, :count).by(1)

      expect(invite.reload).to be_accepted
      expect(invite.organizer_position).to have_attributes(
        user: invite.user,
        event: invite.event,
        role: invite.role,
        is_signee: true,
        fiscal_sponsorship_contract: contract,
        first_time: true
      )
      expect(invite.reject).to be false
    end

    context "for an existing team member" do
      let(:invite) { create(:organizer_position_invite, :accepted) }

      it "updates their contract without creating another position" do
        position = invite.organizer_position
        sign_as(:signee)
        sign_as(:cosigner)

        expect { sign_as(:hcb) }.not_to change(OrganizerPosition, :count)
        expect(position.reload.fiscal_sponsorship_contract).to eq(contract)
      end
    end
  end

  describe "#accept" do
    it "can be accepted" do
      invite = create(:organizer_position_invite)
      expect(OrganizerPosition).to receive(:new)
      expect(invite.accept).to eq(true)
      expect(invite).to be_accepted
    end

    it "can't be accepted when canceled" do
      invite = create(:organizer_position_invite, :canceled)
      expect(OrganizerPosition).not_to receive(:new)
      expect(invite.accept).to eq(false)
      expect(invite).not_to be_accepted
    end

    it "can't be accepted when already accepted" do
      invite = create(:organizer_position_invite, :accepted)
      expect(invite).to be_accepted
      expect(OrganizerPosition).not_to receive(:new)
      expect(invite.accept).to eq(false)
    end

    it "only creates one organizer position when accepted twice from stale copies" do
      invite = create(:organizer_position_invite)
      stale_copy = OrganizerPositionInvite.find(invite.id)

      expect(invite.accept).to eq(true)
      expect(stale_copy.accept).to eq(false)
      expect(OrganizerPosition.where(event: invite.event, user: invite.user).count).to eq(1)
    end
  end

  describe "#reject" do
    it "can be rejected" do
      invite = create(:organizer_position_invite)
      expect(invite.reject).to eq(true)
      expect(invite).to be_rejected
    end

    it "can't be rejected when canceled" do
      invite = create(:organizer_position_invite, :canceled)
      expect(invite.reject).to eq(false)
      expect(invite).not_to be_rejected
    end

    it "can't be rejected twice" do
      invite = create(:organizer_position_invite, :rejected)
      expect(invite).to be_rejected
      expect(invite.reject).to eq(false)
    end
  end

  describe "#cancel" do
    it "can be canceled" do
      invite = create(:organizer_position_invite)
      expect(invite.cancel(cancelled_by: invite.sender)).to eq(true)
      expect(invite).to be_cancelled
    end

    it "can't be canceled when already accepted" do
      invite = create(:organizer_position_invite, :accepted)
      expect(invite.cancel(cancelled_by: invite.sender)).to eq(false)
    end

    it "can't be canceled when already rejected" do
      invite = create(:organizer_position_invite, :rejected)
      expect(invite.cancel(cancelled_by: invite.sender)).to eq(false)
    end
  end

  describe "activity" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    def activities(invite, key)
      PublicActivity::Activity.where(trackable: invite, key: "organizer_position_invite.#{key}")
    end

    it "logs accepting, owned by the invitee" do
      invite = create(:organizer_position_invite)
      invite.accept

      expect(activities(invite, :accepted).sole).to have_attributes(owner: invite.user, recipient: invite.user, event_id: invite.event_id)
    end

    it "doesn't log accepting a self-invite" do
      invite = create(:organizer_position_invite, :sent_to_self)

      expect(invite).to be_accepted
      expect(activities(invite, :accepted)).to be_empty
    end

    it "doesn't log a failed accept" do
      invite = create(:organizer_position_invite, :canceled)
      invite.accept

      expect(activities(invite, :accepted)).to be_empty
    end

    it "logs accepting when the contract is signed" do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      invite = create(:organizer_position_invite, is_signee: true)
      contract = Contract::FiscalSponsorship.create!(contractable: invite, external_service: :manual)
      contract.parties.create!(user: invite.user, role: :signee)
      contract.mark_sent!
      contract.parties.each(&:mark_signed!)

      expect(invite.reload).to be_accepted
      expect(activities(invite, :accepted).sole).to have_attributes(owner: invite.user, recipient: invite.user)
    end

    it "logs rejecting, owned by the invitee" do
      invite = create(:organizer_position_invite)
      invite.reject

      expect(activities(invite, :rejected).sole).to have_attributes(owner: invite.user, recipient: invite.user, event_id: invite.event_id)
    end

    it "doesn't log a failed reject" do
      invite = create(:organizer_position_invite, :canceled)
      invite.reject

      expect(activities(invite, :rejected)).to be_empty
    end

    it "logs cancelling, owned by whoever cancelled it" do
      invite = create(:organizer_position_invite)
      manager = create(:user)
      invite.cancel(cancelled_by: manager)

      expect(activities(invite, :cancelled).sole).to have_attributes(owner: manager, recipient: invite.user, event_id: invite.event_id)
    end

    it "doesn't log a failed cancel" do
      invite = create(:organizer_position_invite, :rejected)
      invite.cancel(cancelled_by: invite.sender)

      expect(activities(invite, :cancelled)).to be_empty
    end
  end

  context "when sending another invite to an existing user" do
    it "fails validation" do
      invite = create(:organizer_position_invite)
      expect(invite.accept).to eq(true)

      expect(build(:organizer_position_invite, event: invite.event, user: invite.user)).to_not be_valid
    end

    it "fails validation when pending invite" do
      invite = create(:organizer_position_invite)

      expect(build(:organizer_position_invite, event: invite.event, user: invite.user)).to_not be_valid
    end
  end
end
