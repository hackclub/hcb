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
    find("label", text: "Reimbursements").click
    expect(page).to have_text("Regional travel")
    expect(page).to have_css("output", text: "$10,000")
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
