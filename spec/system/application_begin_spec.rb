# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application start page", type: :system do
  it "requires an age and shows the guidance for the selected age" do
    visit new_application_path(ref: "arts&tech")

    click_button "Start application"
    expect(page).to have_css("input[name=teen_led]:invalid", count: 2, visible: :all)
    expect(page).to have_no_css(".app-begin__hint")

    choose "Over 18", allow_label_click: true
    expect(page).to have_button("Apply with AI")
    expect(page).to have_text("Most teams get set up in 2–5 business days.")
    choose "18 or under", allow_label_click: true
    expect(page).to have_text("Teen-led projects have no minimum budget")
    expect(page).to have_no_text("Most teams get set up")
    expect(page).to have_no_button("Apply with AI")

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

  it "shows six linked funders on desktop and four groups of three on phones" do
    visit new_application_path

    within("section[aria-label='Funders HCB works with']") do
      expect(page).to have_css("a[href] img", count: 6)
      expect(page).to have_no_button

      original_size = page.current_window.size
      page.current_window.resize_to(390, 844)
      expect(page).to have_css("button", count: 4)
      find("button[aria-label='Show funder group 2']").click
      expect(page).to have_css("a[href] img", count: 3)
      expect(page).to have_css("img[alt='Ford Foundation']")
      expect(page).to have_no_css("img[alt='Gates Foundation']")
    ensure
      page.current_window.resize_to(*original_size) if original_size
    end
  end
end
