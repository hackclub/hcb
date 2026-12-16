# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Example ledger on the marketing guides", type: :system do
  %w[/for/funders /for/ai-safety /for/ai-safety/grantmakers].each do |path|
    it "shows the read-only ledger and applies only submitted searches on #{path}" do
      visit "#{path}#ledger"

      within("#ledger") do
        expect(page).to have_text("Read-only access")
        expect(page).to have_no_text("Running balance")
        search = find("input[aria-label='Search example transactions']")
        search.click
        expect(search).to match_css(":focus", style: { "outline-style" => "none" })
        expect(page).to have_css(".ais-ledger__search:focus-within", style: { "box-shadow" => /inset/ })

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
end
