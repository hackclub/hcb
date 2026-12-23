# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Google Workspace activities", type: :system do
  let(:manager) { create(:user, full_name: "Morgan Manager") }
  let(:member) { create(:user, full_name: "Casey Member") }
  let(:event) { create(:event, name: "Hack The Seas") }
  let(:remote_org_unit) { double("remoteOrgUnit", org_unit_id: "id:1234", org_unit_path: "/Events/Hack The Seas") }

  before do
    # Not first visits, so the welcome overlay doesn't cover the page
    create(:organizer_position, event:, user: manager, role: :manager, first_time: false)
    create(:organizer_position, event:, user: member, role: :member, first_time: false)
    Flipper.enable(:google_workspace, event)

    # PublicActivity's switch is thread-local, and the app server runs in
    # another thread, so `with_tracking` alone wouldn't reach the requests.
    allow(PublicActivity).to receive(:enabled?).and_return(true)

    # Nothing here talks to Google or looks up DNS.
    allow_any_instance_of(GSuiteService::Verify).to receive(:results).and_return(Hash.new(false))
    allow_any_instance_of(Partners::Google::GSuite::CreateDomain).to receive(:run)
    allow_any_instance_of(Partners::Google::GSuite::DeleteDomain).to receive(:run)
    allow_any_instance_of(GSuiteService::FindOrCreateRemoteOrgUnit).to receive(:run).and_return(remote_org_unit)
    allow_any_instance_of(Partners::Google::GSuite::CreateUser).to receive(:run)
  end

  def audit_log
    visit edit_event_path(event, tab: "audit_log")
    page
  end

  # Opens an account's "more" menu and confirms the action in it.
  def act_on_account(action)
    find("[data-behavior~=menu_toggle]", match: :first).click
    click_on action
    click_on "Confirm"
  end

  it "shows the manager setting up the domain" do
    sign_in(manager)
    visit event_g_suite_overview_path(event_id: event.slug)

    fill_in "Your domain", with: "hacktheseas.org"
    click_on "Configure"
    expect(page).to have_text("hacktheseas.org")

    expect(audit_log).to have_text("You set up Google Workspace for hacktheseas.org")
    expect(page).to have_link(href: event_g_suite_overview_path(event_id: event.slug))
  end

  context "with a verified domain" do
    let!(:g_suite) { create(:g_suite, event:, domain: "hacktheseas.org", aasm_state: "verified", created_by: manager) }

    it "shows each account change, credited to whoever made it" do
      sign_in(manager)
      visit event_g_suite_overview_path(event_id: event.slug)

      fill_in "Address", with: "jane"
      fill_in "Backup email", with: "jane@example.com"
      click_on "Create"
      expect(page).to have_text("Google Workspace account created.")

      act_on_account("Suspend")
      expect(page).to have_text("jane@hacktheseas.org has been successfully suspended.")

      act_on_account("Re-activate")
      expect(page).to have_text("jane@hacktheseas.org has been successfully re-activated.")

      act_on_account("Delete")
      expect(page).to have_text("Google Workspace account deleted successfully.")

      audit_log
      expect(page).to have_text("You created the Google Workspace account jane@hacktheseas.org")
      expect(page).to have_text("You suspended the Google Workspace account jane@hacktheseas.org")
      expect(page).to have_text("You unsuspended the Google Workspace account jane@hacktheseas.org")
      expect(page).to have_text("You deleted the Google Workspace account jane@hacktheseas.org")

      sign_in(member)
      expect(audit_log).to have_text("Morgan Manager deleted the Google Workspace account jane@hacktheseas.org")
    end

    it "doesn't show password resets" do
      account = create(:g_suite_account, g_suite:, address: "jane@hacktheseas.org")
      allow_any_instance_of(GSuiteAccount).to receive(:reset_password!).and_return(true)

      sign_in(manager)
      visit event_g_suite_overview_path(event_id: event.slug)
      act_on_account("Reset password")
      expect(page).to have_text("We just sent reset instructions to the backup email for #{account.address}.")

      expect(audit_log).to have_no_text("jane@hacktheseas.org")
    end

    it "shows what HCB's jobs did to the domain, without an owner" do
      g_suite.mark_verification_error!
      GSuite::Revocation.create!(g_suite:, reason: :invalid_dns)

      sign_in(manager)
      audit_log

      expect(page).to have_text("hacktheseas.org stopped passing DNS verification for Google Workspace")
      expect(page).to have_text("Google Workspace for hacktheseas.org will be revoked because its DNS records are invalid")
      expect(page).to have_no_text("You hacktheseas.org")
    end

    it "logs verification once, however many times the scan runs" do
      g_suite.update!(aasm_state: "verifying")
      g_suite.mark_verified!
      # A later scan finds it already verified, so there's no transition to log
      expect { g_suite.mark_verified! }.to raise_error(AASM::InvalidTransition)

      sign_in(manager)

      expect(audit_log).to have_text("hacktheseas.org is verified and ready to use with Google Workspace", count: 1)
    end

    it "keeps rendering the feed after the domain is deleted" do
      account = create(:g_suite_account, g_suite:, address: "jane@hacktheseas.org")
      g_suite.record_activity("account_created", owner: manager, address: account.address)
      g_suite.destroy!

      sign_in(manager)
      audit_log

      row = find("li", text: "You created the Google Workspace account jane@hacktheseas.org", match: :first)
      expect(row).to have_no_link(href: event_g_suite_overview_path(event_id: event.slug))
    end
  end
end
