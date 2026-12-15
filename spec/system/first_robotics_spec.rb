# frozen_string_literal: true

require "rails_helper"

RSpec.describe "FIRST Robotics landing page", type: :system do
  it "switches the feature example without changing the season budget" do
    visit first_robotics_path

    expect(page).to have_text("REV Robotics")
    find("label", text: "Sponsor invoices").click
    expect(page).to have_text("Drivetrain sponsorship")
    expect(page).to have_no_text("REV Robotics")
    find("label", text: "Donations").click
    expect(page).to have_text("Send us to regionals!")
    find("label", text: "Tap to Pay").click
    expect(page).to have_css(".first-tour__phone img[alt*='New Donation']")
    find("label", text: "Reimbursements").click
    expect(page).to have_text("Regional travel")
    expect(page).to have_css("output", text: "$10,000")
  end

  it "keeps the feature controls in one row and the tour steady on small phones" do
    original_size = current_window.size
    current_window.resize_to(320, 750)
    visit first_robotics_path

    within(".first-tour") do
      expect(all("label").map(&:text)).to eq(["Cards", "Invoices", "Donations", "Tap to Pay", "Expenses"])
      expect(page.evaluate_script("Array.from(document.querySelectorAll('.first-tour label'), e => e.offsetTop)").uniq.size).to eq(1)
      height = page.evaluate_script("document.querySelector('.first-tour').offsetHeight")
      find("label", text: "Expenses").click
      expect(page).to have_text("Regional travel")
      expect(page.evaluate_script("document.querySelector('.first-tour').offsetHeight")).to eq(height)
      expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")).to be(true)
    end
  ensure
    current_window.resize_to(*original_size)
  end

  it "walks through a real team's balance, transactions and spending" do
    visit first_robotics_path

    within(".first-dashboard") do
      expect(page).to have_css("img[alt*='balance chart']")
      find("label", text: "Transactions").click
      expect(page).to have_css("img[alt*='transaction history']")
      find("label", text: "Spending").click
      expect(page).to have_css("img[alt*='spending charts']")
      expect(page).to have_no_css("img[alt*='balance chart']")
    end
  end

  it "calculates a fundraising goal that covers the fee on incoming funds" do
    visit first_robotics_path

    expect(page).to have_css("output", text: "$10,000")
    expect(page).to have_field("Robot parts", readonly: false)
    fill_in "Robot parts", with: "2640"
    expect(page).to have_text("Team expenses $7,440", normalize_ws: true)
    expect(page).to have_text("HCB fee (7%) $560", normalize_ws: true)
    expect(page).to have_css("output", text: "$8,000")

    fill_in "Travel", with: "-10"
    expect(page).to have_css("#budget-error")
    expect(page).to have_css("output", text: "–")

    fill_in "Travel", with: "1,800.93"
    expect(page).to have_no_css("#budget-error")
    expect(page).to have_css("output", text: "$8,001")
  end
end
