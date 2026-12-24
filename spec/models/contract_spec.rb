# frozen_string_literal: true

require "rails_helper"

RSpec.describe Contract, type: :model do
  describe "#standard_fiscal_sponsorship?" do
    it "is false unless a subclass says otherwise" do
      expect(Contract::PayrollPosition.new.standard_fiscal_sponsorship?).to be false
    end
  end

  describe "#mark_voided! archival behavior" do
    let_it_be(:payee) { create(:payee) }
    let_it_be(:position) { create(:payroll_position, payee:) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    it "does not contact DocuSeal for a contract that was never sent" do
      contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false)

      expect { contract.mark_voided!(reissuing: true) }.not_to raise_error
      expect(contract).to be_voided
    end

  end

  describe "#latest_reissued_contract" do
    let_it_be(:payee) { create(:payee) }
    let_it_be(:position) { create(:payroll_position, payee:) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    it "returns nil when the contract has not been reissued" do
      contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false)

      expect(contract.latest_reissued_contract).to be_nil
    end

    it "returns the terminal contract in a reissue chain" do
      first = Contract::PayrollPosition.create!(contractable: position, include_videos: false)
      first.mark_voided!(reissuing: true)

      second = Contract::PayrollPosition.create!(contractable: position, include_videos: false, reissue_of: first)
      second.mark_voided!(reissuing: true)

      third = Contract::PayrollPosition.create!(contractable: position, include_videos: false, reissue_of: second)

      expect(first.latest_reissued_contract).to eq(third)
      expect(second.latest_reissued_contract).to eq(third)
      expect(third.latest_reissued_contract).to be_nil
    end
  end
end
