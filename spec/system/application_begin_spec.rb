# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application start page", type: :system do
  it "requires an age and shows the guidance for the selected age" do
    visit new_application_path(ref: "arts&tech")

    click_button "Start application"
    expect(page).to have_css("input[name=teen_led]:invalid", count: 2, visible: :all)
    expect(page).to have_no_css(".app-begin__hint")

    choose "Over 18", allow_label_click: true
    expect(page).to have_text("Most teams get set up in 2–5 business days.")
    choose "18 or under", allow_label_click: true
    expect(page).to have_text("Teen-led projects have no minimum budget")
    expect(page).to have_no_text("Most teams get set up")

    click_button "Start application"
    return_to = start_applications_path(teen_led: "true", referral_code: "arts&tech")
    expect(page).to have_field("login[return_to]", type: "hidden", with: return_to, visible: :all)
  end

  it "continues a draft on the selected path" do
    application = create(:event_application, teen_led: true)
    session = create(:user_session, user: application.user, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

    visit application_path(application)
    expect(page).to have_text("Teen-led projects have no minimum budget")
    choose "Over 18", allow_label_click: true
    click_button "Continue application"

    expect(page).to have_current_path(project_info_application_path(application))
    expect(page).to have_field("annual_budget_field")
    expect(application.reload).not_to be_teen_led
  end

  it "keeps the testimonials readable and skips hidden biography links when tabbing" do
    visit new_application_path

    expect(page).to have_css("figure > blockquote", count: 2)
    all("figure").each do |testimonial|
      within(testimonial) do
        author = find("summary")
        author.click
        expect(page).to have_css("details[open] a")

        author.send_keys(:enter, :tab)
        expect(page).to have_css("figcaption a:focus[href^='https://hcb.hackclub.com/']")
        expect(page).to have_no_css("details[open]")
      end
    end
  end

  it "rotates six funders at a time with pause and next controls" do
    visit new_application_path

    within(".app-begin__funders") do
      expect(page).to have_css("#funder-wall > li", count: 6)

      click_button "Pause logo rotation"
      expect(page).to have_button("Play logo rotation")
      expect(page).to have_no_button("Pause logo rotation")
      expect(page).to have_css("button [data-funder-wall-target='playIcon']")
      expect(page).to have_no_css("button [data-funder-wall-target='pauseIcon']")
      first_six = all("#funder-wall img:not([aria-hidden])").map { |img| img[:alt] }

      click_button "Show next funders"
      expect(page).to have_css("#funder-wall > li", count: 6)
      next_six = all("#funder-wall img").map { |img| img[:alt] }
      expect(next_six & first_six).to be_empty
      expect(find("[role=status]", visible: :all).text(:all)).to eq("Showing #{next_six.join(", ")}.")

      click_button "Play logo rotation"
      expect(page).to have_button("Pause logo rotation")
      expect(page).to have_css("button [data-funder-wall-target='pauseIcon']")
      expect(page).to have_no_css("button [data-funder-wall-target='playIcon']")
    end
  end
end
