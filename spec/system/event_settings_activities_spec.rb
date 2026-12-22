# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Organization settings activities", type: :system do
  let(:manager) { create(:user, full_name: "Morgan Manager") }
  let(:reader) { create(:user, full_name: "Riley Reader") }
  let(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let(:event) do
    create(:event, :card_grant_event, name: "Hack The Seas", aasm_state: "approved", plan_type: Event::Plan::HackClubAffiliate,
                                      is_public: false, donation_page_enabled: false, reimbursements_require_organizer_peer_review: false)
  end

  before do
    # `first_time: false` skips the welcome overlay, which covers the forms
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
    create(:organizer_position, user: reader, event:, role: :reader, first_time: false)
    # Changing transparency emails the organization as whoever PaperTrail
    # recorded, falling back to the system user
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  def settings_activities
    PublicActivity::Activity.where(trackable: event, key: "event.update")
  end

  # Settings tabs hold several forms, each with its own "Update" buttons.
  # Submits the form that holds `field`, and waits for the save.
  def submit_form_with(field, flash: true)
    # Cleared by a full page load, so the wait below can tell the reload happened
    page.execute_script("window.beforeSave = true") unless flash
    within(find_field(field, visible: :all).find(:xpath, "ancestor::form[1]")) do
      click_on "Update", match: :first
    end
    return expect(page).to have_text("Organization successfully updated.") if flash

    # Without the flash, wait for the full reload that follows the save, so
    # a `visit` straight after doesn't race it
    Timeout.timeout(Capybara.default_max_wait_time) { sleep 0.05 while page.evaluate_script("window.beforeSave") }
    expect(page).to have_no_css("turbo-frame[busy]", visible: :all)
  end

  def visit_audit_log
    visit edit_event_path(event.reload, tab: "audit_log")
  end

  context "as a manager" do
    before { sign_in(manager) }

    it "logs turning transparency on, for the manager and the rest of the team" do
      visit edit_event_path(event, tab: "details")
      check "event_is_public", allow_label_click: true
      submit_form_with("event_is_public")

      visit_audit_log
      expect(page).to have_text("You made the org's finances public", count: 1)

      sign_in(reader)
      visit_audit_log
      expect(page).to have_text("Morgan Manager made the org's finances public")
    end

    it "logs changing the organization's URL" do
      visit edit_event_path(event, tab: "details")
      fill_in "event_slug", with: "sea-hackers"
      submit_form_with("event_slug")

      expect(event.reload.slug).to eq("sea-hackers")
      visit_audit_log
      expect(page).to have_text("You changed the org's URL to /sea-hackers")
    end

    it "logs turning the donation page on" do
      visit edit_event_path(event, tab: "donations")
      check "event_donation_page_enabled", allow_label_click: true
      # The donations tab reloads after saving, which drops the flash
      submit_form_with("event_donation_page_enabled", flash: false)

      visit_audit_log
      expect(page).to have_text("You turned the donation page on")
    end

    it "logs turning peer review for reimbursements on" do
      # The setting only shows when there's someone else to review
      create(:organizer_position, event:, role: :manager, first_time: false)

      visit edit_event_path(event, tab: "reimbursements")
      check "event_reimbursements_require_organizer_peer_review", allow_label_click: true
      submit_form_with("event_reimbursements_require_organizer_peer_review")

      visit_audit_log
      expect(page).to have_text("You turned peer review for reimbursements on")
    end

    it "says grant spending restrictions changed without listing them" do
      visit edit_event_path(event, tab: "card_grants")
      fill_in "Approved merchant IDs", with: "445566778, 998877665"
      fill_in "Approved merchant categories", with: "fast_food_restaurants"
      submit_form_with("Approved merchant IDs")

      visit_audit_log
      expect(page).to have_text("You changed grant spending restrictions", count: 1)
      expect(page).to have_no_text("445566778")
      expect(page).to have_no_text("fast_food_restaurants")
    end

    it "logs nothing for settings that aren't tracked" do
      visit edit_event_path(event, tab: "card_grants")
      fill_in "Invitation message", with: "Welcome aboard!"
      submit_form_with("Invitation message")

      expect(event.card_grant_setting.reload.invite_message).to eq("Welcome aboard!")
      expect(settings_activities).to be_empty
    end
  end

  context "as an admin" do
    before do
      # The admin tab looks the organization up in Airtable
      allow_any_instance_of(Event).to receive(:airtable_record).and_return(nil)
      sign_in(admin)
    end

    it "logs a rename and a freeze from one save as one row" do
      visit edit_event_path(event, tab: "admin")
      fill_in "event_name", with: "Sea Hackers"
      check "event_financially_frozen", allow_label_click: true
      submit_form_with("event_name")

      visit_audit_log
      expect(page).to have_text("You renamed the org from Hack The Seas to Sea Hackers and froze the org's finances", count: 1)
      expect(settings_activities.count).to eq(1)

      sign_in(manager)
      visit_audit_log
      expect(page).to have_text("Ada Admin renamed the org from Hack The Seas to Sea Hackers and froze the org's finances")
    end

    it "logs a plan change, and the freeze it causes, as one row" do
      old_label = Event::Plan::HackClubAffiliate.new.label
      new_label = Event::Plan::Terminated.new.label

      visit edit_event_path(event, tab: "admin")
      select new_label, from: "event_plan"
      submit_form_with("event_plan")

      expect(event.reload).to be_financially_frozen
      visit_audit_log
      expect(page).to have_text("You changed the plan from #{old_label} to #{new_label} and froze the org's finances", count: 1)
      expect(settings_activities.count).to eq(1)
    end
  end
end
