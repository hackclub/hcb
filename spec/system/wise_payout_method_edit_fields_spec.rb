# frozen_string_literal: true

require "rails_helper"

# A Wise method's bank fields sit in per-currency sections that JS shows and enables. Reached by a Turbo
# visit, the edit form used to hide them all, and saving it replaced the method with one that had none.
RSpec.describe "Editing a Wise payout method", type: :system do
  let(:user) { create(:user) }
  let!(:payout_method) do
    details = create(:wise_transfer_payout_method_details, currency: "PHP", account_holder: "Fiona Hackworth", bank_name: "BDO", account_number: "123456789")
    user.personal_legal_entity.payout_methods.create!(default: true, details:)
  end

  before { sign_in(user) }

  def edit_form
    find("form[action='#{payout_method_path(payout_method)}']")
  end

  def expect_bank_fields_to_be_editable
    find(".payout-methods__row button", text: "Edit").click

    within edit_form do
      expect(page).to have_field("Account number", with: "123456789", disabled: false)
      expect(page).to have_field("Name of financial institution", disabled: false)
    end
  end

  it "shows the bank fields when the page is reached from another settings tab" do
    visit "/my/settings/security"
    click_on "Payouts"
    expect(page).to have_css(".payout-methods__row")

    expect_bank_fields_to_be_editable
  end

  it "shows the bank fields after navigating away and back" do
    visit settings_payouts_path
    click_on "Security"
    expect(page).to have_no_css(".payout-methods__row")
    page.go_back
    expect(page).to have_css(".payout-methods__row")

    expect_bank_fields_to_be_editable
  end

  it "keeps the bank details when saved after a Turbo visit" do
    visit "/my/settings/security"
    click_on "Payouts"
    find(".payout-methods__row button", text: "Edit").click
    within(edit_form) { fill_in "Nickname (optional)", with: "Savings" }
    find(".payout-methods__row button", text: "Save").click

    expect(page).to have_text("Payout method updated.", wait: 10)
    details = user.personal_legal_entity.reload.default_payout_method.details
    expect(details.account_number).to eq("123456789")
    expect(details.bank_name).to eq("BDO")
  end
end
