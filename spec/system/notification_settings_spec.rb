# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Notification settings", type: :system do
  let(:user) { create(:user, email: "organizer@example.com") }
  let(:event) { create(:event, name: "Scrapyard") }
  let(:other_event) { create(:event, name: "Daydream") }

  before do
    create(:organizer_position, user:, event:)
    create(:organizer_position, user:, event: other_event)
    allow(StripeService::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_123"))
    allow(StripeService::PaymentIntent).to receive(:create).and_return(Stripe::PaymentIntent.construct_from(id: "pi_123", amount: 12_34, amount_received: 0, status: "processing", client_secret: "pi_123_secret"))
    sign_in(user)
  end

  # The checkbox itself is visually hidden behind its slider
  def flip(type_name)
    row = find(".field--checkbox", text: type_name)
    row.find(".slider").click
  end

  def switched_on?(type_name)
    find(".field--checkbox", text: type_name).find("input[type=checkbox]", visible: :all).checked?
  end

  def donation_notification_recipients(event)
    DonationMailer.with(donation: create(:donation, event:)).notification.to
  end

  it "turns an email off for every organization" do
    visit settings_notifications_path

    expect(switched_on?("New donations")).to be(true)
    flip("New donations")
    click_on "Save settings"

    expect(page).to have_content("Saved your notification settings.")
    expect(switched_on?("New donations")).to be(false)
    expect(switched_on?("Donation goal reached")).to be(true)
    expect(donation_notification_recipients(event)).not_to include("organizer@example.com")
    expect(donation_notification_recipients(other_event)).not_to include("organizer@example.com")
  end

  it "customizes one organization, then resets it" do
    visit settings_notifications_path
    click_on "Scrapyard"

    expect(page).to have_content("What you change here only applies to emails about Scrapyard.")
    expect(page).to have_no_link("Reset to defaults")
    flip("New donations")
    click_on "Save settings"

    expect(page).to have_content("Saved your notification settings for Scrapyard.")
    expect(switched_on?("New donations")).to be(false)
    expect(find(".field--checkbox", text: "New donations")).to have_content("Custom")
    expect(donation_notification_recipients(event)).not_to include("organizer@example.com")
    expect(donation_notification_recipients(other_event)).to include("organizer@example.com")

    click_on "All notification settings"
    expect(switched_on?("New donations")).to be(true)
    expect(find("li", text: "Scrapyard")).to have_content("1 custom setting")
    expect(find("li", text: "Daydream")).to have_content("Default")

    click_on "Scrapyard"
    click_on "Reset to defaults"
    within(".swal-modal") { click_on "Confirm" }

    expect(page).to have_content("Scrapyard now uses your default notification settings.")
    expect(switched_on?("New donations")).to be(true)
    expect(page).to have_no_content("Custom")
    expect(donation_notification_recipients(event)).to include("organizer@example.com")
  end

  it "saves how to hear about card charges along with the switches" do
    visit settings_notifications_path

    find("label[for=charge_notifications_email]").click
    flip("Invoice paid")
    click_on "Save settings"

    expect(page).to have_content("Saved your notification settings.")
    expect(user.reload.charge_notifications).to eq("email")
    expect(user.notify?("invoice.paid")).to be(false)
    expect(find("#charge_notifications_email", visible: :all)).to be_checked
  end

  it "labels each switch for assistive technology and works from the keyboard" do
    visit settings_notifications_path

    switch = find("#notification_donation_received", visible: :all)
    expect(find("##{switch["aria-labelledby"]}").text).to eq("New donations")
    expect(find("##{switch["aria-describedby"]}").text).to eq("Each time someone donates to your organization.")

    execute_script("arguments[0].focus()", switch)
    page.driver.browser.keyboard.type(:space)
    expect(switch).not_to be_checked
  end
end
