# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Funder grant planner", type: :system do
  it "totals grants as they are edited and recovers from invalid amounts" do
    visit funders_path

    within(".grant-planner") do
      expect(page).to have_css("output", text: "$100,000")
      shares = all(".grant-planner__share")
      expect(shares.first[:style]).to include("50%")
      fill_in "Open source", with: "2.5k"
      expect(page).to have_css("output", text: "$52,500")
      fill_in "AI research", with: "$1,000.25"
      expect(page).to have_field("Open source", with: "$2,500")
      expect(page).to have_css("output", text: "$28,500.25")
      expect(shares.first[:style]).to include("--share: 8.77")

      fill_in "Mutual aid", with: "1,5M"
      expect(page).to have_css("[role=alert]")
      expect(page).to have_css("output", text: "–")
      find_field("Mutual aid").send_keys([:control, "a"], :backspace)
      expect(page).to have_no_css("[role=alert]")
      expect(page).to have_css("output", text: "$18,500.25")
    end
  end
end
