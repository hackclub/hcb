# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Contract parties", type: :request do
  let_it_be(:position) { create(:payroll_position) }

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  def contractor_party(email:, state:, reissue_of: nil)
    contract = Contract::PayrollPosition.create!(contractable: position, include_videos: false, reissue_of:)
    party = contract.parties.create!(role: :contractor, external_email: email)
    contract.update_columns(aasm_state: state)
    party
  end

  describe "GET /contract/parties/:id for a voided contract" do
    let!(:old_party) { contractor_party(email: "old@example.com", state: "voided") }

    it "redirects to the same person's party on the reissued contract" do
      new_party = contractor_party(email: "old@example.com", state: "sent", reissue_of: old_party.contract)

      get contract_party_path(old_party)

      expect(response).to redirect_to(contract_party_path(new_party))
    end

    it "follows a chain of reissued contracts to the latest replacement" do
      middle_party = contractor_party(email: "old@example.com", state: "voided", reissue_of: old_party.contract)
      latest_party = contractor_party(email: "old@example.com", state: "sent", reissue_of: middle_party.contract)

      get contract_party_path(old_party)

      expect(response).to redirect_to(contract_party_path(latest_party))
    end

    it "redirects when the reissued contract is already signed" do
      signed_party = contractor_party(email: "old@example.com", state: "signed", reissue_of: old_party.contract)

      get contract_party_path(old_party)

      expect(response).to redirect_to(contract_party_path(signed_party))
    end

    it "shows the voided page when the replacement is not linked via reissue_of" do
      contractor_party(email: "old@example.com", state: "sent")

      get contract_party_path(old_party)

      expect(response.body).to include("This agreement has been voided")
    end

    it "shows the voided page when the reissued contract has not been sent yet" do
      contractor_party(email: "old@example.com", state: "pending", reissue_of: old_party.contract)

      get contract_party_path(old_party)

      expect(response.body).to include("This agreement has been voided")
    end

    it "shows the voided page when the reissued contract is for someone else" do
      contractor_party(email: "new@example.com", state: "sent", reissue_of: old_party.contract)

      get contract_party_path(old_party)

      expect(response.body).to include("This agreement has been voided")
    end

    it "redirects an HCB admin to the HCB party on the reissued contract" do
      admin = create(:user, :make_admin)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(create(:user_session, user: admin))
      new_party = contractor_party(email: "new@example.com", state: "sent", reissue_of: old_party.contract)

      get contract_party_path(old_party.contract.party(:hcb))

      expect(response).to redirect_to(contract_party_path(new_party.contract.party(:hcb)))
    end
  end
end
