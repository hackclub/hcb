# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::PositionPolicy, type: :policy do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }
  let_it_be(:payee) { create(:payee, event:) }
  let_it_be(:position) { create(:payroll_position, payee:) }

  subject { described_class.new(position, user: user) }

  before do
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  describe "#edit? / #update?" do
    it "is allowed before the contract is fully signed" do
      expect(subject.apply(:edit?)).to eq(true)
      expect(subject.apply(:update?)).to eq(true)
    end

    it "is denied once the position's contract has been fully signed" do
      contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false)
      contract.update_column(:aasm_state, "signed")

      expect(subject.apply(:edit?)).to eq(false)
      expect(subject.apply(:update?)).to eq(false)
    end

    it "ignores a voided contract when deciding whether terms are locked" do
      contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false)
      contract.update_column(:aasm_state, "voided")

      expect(subject.apply(:edit?)).to eq(true)
    end
  end

  describe "#contract?" do
    it "remains allowed once the contract is fully signed (view-only success state)" do
      contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false)
      contract.update_column(:aasm_state, "signed")

      expect(subject.apply(:contract?)).to eq(true)
    end
  end

  describe "#renew?" do
    it "is allowed for an active or expired position" do
      position.update!(aasm_state: "onboarded")
      expect(subject.apply(:renew?)).to eq(true)

      position.update!(aasm_state: "expired")
      expect(subject.apply(:renew?)).to eq(true)
    end

    it "is denied for a terminated position" do
      position.update!(aasm_state: "terminated")
      expect(subject.apply(:renew?)).to eq(false)
    end

    it "is denied for a reader" do
      position.update!(aasm_state: "onboarded")
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader)

      expect(described_class.new(position, user: reader).apply(:renew?)).to eq(false)
    end
  end
end
