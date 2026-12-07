# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Editing a Wise payout method from a reimbursement report", type: :system do
  it "shows the saved currency and account type in the lazy payout dialog" do
    user = create(:user)
    session = create(:user_session, user:, expiration_at: 1.day.from_now, verified: true)
    allow_any_instance_of(ApplicationController).to receive(:find_current_session).and_return(session)
    report = create(:reimbursement_report, user:)
    details = create(:wise_transfer_payout_method_details, currency: "CNY", account_type: "unionpay", account_number: "6212345678901234", allow_unsupported_recipient: true)
    user.personal_legal_entity.payout_methods.create!(default: true, details:)

    visit reimbursement_report_path(report)
    find("[data-modal='edit_payout']").click

    within "#report_payout_methods" do
      click_on "Edit"

      expect(page).to have_select("user[payout_method_wise_transfer][currency]", selected: "CNY")
      expect(page).to have_select("user[payout_method_wise_transfer][account_type]", selected: "UnionPay")
      expect(page).to have_text("Wise transfers in CNY are currently not supported.")
    end
  end
end
