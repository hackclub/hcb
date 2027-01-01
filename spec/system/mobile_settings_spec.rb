# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mobile account settings", type: :system do
  let(:user) { create(:user) }

  before do
    sign_in(user)
    page.driver.resize(320, 740)
  end

  it "keeps comment and card notification choices inside the form" do
    visit settings_notifications_path

    form = find("#settings form")
    expect(form.evaluate_script("this.scrollWidth <= this.clientWidth")).to be(true)
    within_fieldset("Transaction comments") do
      find("label", text: "None").click
      expect(page).to have_checked_field("None", visible: :all)
    end

    page.driver.resize(640, 740)
    expect(form.evaluate_script("this.scrollWidth <= this.clientWidth")).to be(true)
  end

  it "keeps the payout details clear of the edit controls" do
    user.personal_legal_entity.payout_methods.create!(default: true, name: "Operations checking", details: create(:ach_transfer_payout_method_details))
    visit settings_payouts_path

    within(".payout-methods__row") do
      click_on "Edit"
      expect(page).to have_button("Save")
      details = find(".ph-mask", text: "6789")
      save_top = find_button("Save").evaluate_script("this.getBoundingClientRect().top")
      expect(details.evaluate_script("this.getBoundingClientRect().bottom")).to be <= save_top
      click_on "Cancel"
      expect(page).to have_button("Edit")
    end
  end

  it "shows the bottom Save button when editing a Wise payout method on phones" do
    create(:legal_entity_payout_method_wise, legal_entity: user.personal_legal_entity, default: true)
    visit settings_payouts_path

    click_button "Edit"
    expect(page).to have_css(".payout-form--managed .actions input[type='submit'][value='Save']", visible: true)
  end
end
