# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Payout method field ids", type: :system do
  let(:user) { create(:user) }
  let!(:check_method) do
    user.personal_legal_entity.payout_methods.create!(default: true, details: create(:check_payout_method_details))
  end
  let!(:wise_method) do
    user.personal_legal_entity.payout_methods.create!(details: create(:wise_transfer_payout_method_details))
  end

  before do
    sign_in(user)
    visit settings_payouts_path
  end

  def focused_within?(selector)
    evaluate_script("!!document.activeElement.closest(#{selector.to_json})")
  end

  it "keeps each payout form's ids to itself" do
    ids = all(".payout-methods [id]", visible: :all).map { it[:id] }
    expect(ids.tally.select { _2 > 1 }.keys).to be_empty

    click_on "Add method"
    within "#add_payout_method_form" do
      find("label", text: "ACH transfer").click
      find("label", text: "Nickname (optional)").click
    end
    expect(focused_within?("#add_payout_method_form")).to be(true)
  end

  it "points a Wise method's date of birth label at its own month box" do
    form_selector = "form[action='#{payout_method_path(wise_method)}']"
    find(".payout-methods__row button[value='#{wise_method.id}']", text: "Edit").click

    within form_selector do
      find("label", text: "Recipient's date of birth").click
    end
    expect(page.active_element).to match_selector("[data-segmented-data-input-target=month]")
    expect(focused_within?(form_selector)).to be(true)
  end
end
