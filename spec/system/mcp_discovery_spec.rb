# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Discovering HCB MCP", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:setup_path) { settings_integrations_path(anchor: "mcp") }

  before do
    create(:reimbursement_report, user:)
    sign_in(user)
  end

  it "gives Wrapped priority and remembers each dismissal without removing the Receipt Bin link" do
    Flipper.enable(:bank_wrapped, user)
    Flipper.enable(:bank_wrapped_discoverability, user)
    visit my_inbox_path

    within("#sidebar") do
      expect(page).to have_link("HCB Wrapped")
      expect(page).to have_no_link(href: setup_path)
      find("button[aria-label='Dismiss']").click
      expect(page).to have_link(href: setup_path)
    end

    visit my_inbox_path
    within("#sidebar") do
      expect(page).to have_no_link("HCB Wrapped")
      expect(page).to have_link(href: setup_path)
      find("button[aria-label='Dismiss']").click
    end

    visit my_inbox_path
    within("#sidebar") do
      expect(page).to have_no_link("HCB Wrapped")
      expect(page).to have_no_link(href: setup_path)
    end
    within("#main-content") { click_link "Set up HCB MCP" }
    expect(page).to have_css("#mcp:focus #mcp_server_url")
  end

  it "links straight to setup in the sidebar when Wrapped isn't being promoted" do
    visit my_cards_path
    within("#sidebar") { click_link "Set up HCB MCP" }

    expect(page).to have_css("#mcp:focus #mcp_server_url")
    expect(page).to have_no_css("#sidebar a[href='#{setup_path}']")
  end
end
