# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Contract parties", type: :request do
  let(:position) { create(:payroll_position) }

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  def contractor_party(email:, state:)
    contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false)
    party = contract.parties.create!(role: :contractor, external_email: email)
    contract.update_columns(aasm_state: state)
    party
  end

  describe "GET /contract/parties/:id for a voided contract" do
    let!(:old_party) { contractor_party(email: "old@example.com", state: "voided") }

    it "redirects to the same person's party on the reissued contract" do
      new_party = contractor_party(email: "old@example.com", state: "sent")

      get contract_party_path(old_party)

      expect(response).to redirect_to(contract_party_path(new_party))
    end

    it "shows the voided page when the reissued contract is for someone else" do
      contractor_party(email: "new@example.com", state: "sent")

      get contract_party_path(old_party)

      expect(response.body).to include("This agreement has been voided")
    end
  end
end
