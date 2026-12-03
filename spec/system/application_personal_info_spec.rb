# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application personal info page", type: :system do
  let(:cosigner_field) { "#event_application_cosigner_email" }

  def visit_personal_info_as(user)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:))

    stub_intl_tel_input

    visit personal_info_application_path(create(:event_application, user:))
  end

  it "asks for a cosigner once an adult changes their birthday to a minor's" do
    visit_personal_info_as(create(:user, birthday: 25.years.ago.to_date))
    expect(page).to have_css("#{cosigner_field}:not([required])", visible: :hidden)

    select 15.years.ago.year.to_s, from: "event_application_birthday_1i"

    expect(page).to have_css("#{cosigner_field}[required]")
  end

  it "stops requiring a cosigner once a minor changes their birthday to an adult's" do
    visit_personal_info_as(create(:user, birthday: 15.years.ago.to_date))
    expect(page).to have_css("#{cosigner_field}[required]")

    select 25.years.ago.year.to_s, from: "event_application_birthday_1i"

    # Hidden but still required would block the form from submitting
    expect(page).to have_css("#{cosigner_field}:not([required])", visible: :hidden)
  end

  # With a year prompt still selected the date can't be parsed, which must not count as a minor
  it "does not treat a birthday without a year as a minor's" do
    visit_personal_info_as(create(:user, birthday: nil))

    select "January", from: "event_application_birthday_2i"
    select "1", from: "event_application_birthday_3i"
    expect(page).to have_css("#{cosigner_field}:not([required])", visible: :hidden)

    select 15.years.ago.year.to_s, from: "event_application_birthday_1i"
    expect(page).to have_css("#{cosigner_field}[required]")
  end

  it "rejects the applicant's own email as the cosigner's" do
    user = create(:user, email: "orpheus+teen@hackclub.com", birthday: 15.years.ago.to_date)
    visit_personal_info_as(user)

    fill_in "event_application_cosigner_email", with: user.email
    expect(page.evaluate_script("document.querySelector('#{cosigner_field}').validity.patternMismatch")).to be(true)

    fill_in "event_application_cosigner_email", with: "parent@hackclub.com"
    expect(page.evaluate_script("document.querySelector('#{cosigner_field}').validity.valid")).to be(true)
  end

  describe "country picker" do
    let(:user) { create(:user, birthday: 25.years.ago.to_date) }
    let(:country_input) { find("#event_application_address_country") }

    def pick_country(query)
      country_input.fill_in(with: query)
      expect(page).to have_css("[role=option]")
      country_input.send_keys(:enter)
    end

    def validation_message
      page.evaluate_script("document.querySelector('#event_application_address_country').validationMessage")
    end

    it "finds a country by its common nickname and autosaves the pick" do
      application = create(:event_application, user:)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(create(:user_session, user:))
      stub_intl_tel_input
      visit personal_info_application_path(application)

      country_input.fill_in(with: "uk")
      expect(first("[role=option]")).to have_text("United Kingdom")
      # Let the autosave typing set off go out first, so it's the pick that has to save.
      sleep 1
      country_input.send_keys(:enter)

      expect(country_input.value).to eq("United Kingdom")
      Timeout.timeout(5) { sleep 0.1 until application.reload.address_country == "GB" }
    end

    it "warns about, then clears the warning for, an unsupported country" do
      visit_personal_info_as(user)

      pick_country("India")
      expect(page).to have_text("HCB is not supported in India")
      expect(validation_message).to be_present

      pick_country("Canada")
      expect(page).to have_no_text("HCB is not supported in")
      expect(validation_message).to be_blank
    end
  end
end
