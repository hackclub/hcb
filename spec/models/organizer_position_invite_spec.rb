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
    let_it_be(:invite) { create(:organizer_position_invite, role: :owner) }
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
        fiscal_sponsorship_contract: contract,
        first_time: true
      )
      expect(invite.reject).to be false
    end

    context "when the contract is voided" do
      let(:invite) { create(:organizer_position_invite, role: :owner) }

      it "makes the invite a manager's again" do
        contract.mark_voided!

        expect(invite.reload).to be_manager
      end

      it "keeps the invite an owner's when the contract is being reissued" do
        contract.mark_voided!(reissuing: true)

        expect(invite.reload).to be_owner
      end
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
      expect(invite.cancel).to eq(true)
      expect(invite).to be_cancelled
    end

    it "can't be canceled when already accepted" do
      invite = create(:organizer_position_invite, :accepted)
      expect(invite.cancel).to eq(false)
    end

    it "can't be canceled when already rejected" do
      invite = create(:organizer_position_invite, :rejected)
      expect(invite.cancel).to eq(false)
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
