# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Example ledger on the funder guide", type: :system do
  it "applies only submitted searches when filtering transactions" do
    visit funders_path

    within(".ais-ledger") do
      search = find("input")
      search.set("payroll")
      expect(page).to have_css("button[aria-label='Search']")
      expect(page).to have_css("tbody tr", count: 12)
      search.send_keys(:enter)
      expect(page).to have_css("tbody tr", count: 2)

      search.set("compute")
      find("button[aria-label='Add filter']").click
      click_button "Outgoing ACH"
      expect(page).to have_css("tbody tr", count: 1, text: "US Payroll")

      find("button[aria-label='Search']").click
      expect(page).to have_text("No matching transactions")
      click_button "Clear filters"
      expect(page).to have_css("tbody tr", count: 12)
      expect(search.value).to be_empty
    end
  end
end
