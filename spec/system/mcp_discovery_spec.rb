# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Discovering HCB MCP", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:setup_path) { settings_integrations_path(anchor: "mcp") }

  before do
    create(:reimbursement_report, user:)
    sign_in(user)
  end

  it "gives Wrapped priority in the sidebar and remembers each dismissal" do
    Flipper.enable(:bank_wrapped, user)
    Flipper.enable(:bank_wrapped_discoverability, user)
    visit my_cards_path

    within("#sidebar") do
      expect(page).to have_link("HCB Wrapped")
      expect(page).to have_no_link(href: setup_path)
      find("button[aria-label='Dismiss']").click
      expect(page).to have_link(href: setup_path)
    end

    visit my_cards_path
    within("#sidebar") do
      expect(page).to have_no_link("HCB Wrapped")
      expect(page).to have_link(href: setup_path)
      find("button[aria-label='Dismiss']").click
    end

    visit my_cards_path
    within("#sidebar") do
      expect(page).to have_no_link("HCB Wrapped")
      expect(page).to have_no_link(href: setup_path)
    end

    visit my_inbox_path
    within("#main-content") { click_link "Set up HCB MCP" }
    expect(page).to have_css("#mcp:focus #mcp_server_url")
  end

  it "omits the sidebar MCP card on the Receipt Bin and remembers dismissing the inline tip" do
    visit my_inbox_path

    within("#sidebar") { expect(page).to have_no_css("#hcb-mcp-dialog", visible: :all) }
    within("#receipt-bin-mcp-callout") do
      expect(page).to have_link("Set up HCB MCP", href: setup_path)
      find("button[aria-label='Dismiss']").click
    end

    expect(page).to have_no_css("#receipt-bin-mcp-callout")

    visit my_inbox_path
    expect(page).to have_no_css("#receipt-bin-mcp-callout")

    visit my_cards_path
    within("#sidebar") { expect(page).to have_link("Set up HCB MCP", href: setup_path) }
  end

  it "links straight to setup in the sidebar when Wrapped isn't being promoted" do
    visit my_cards_path
    within("#sidebar") do
      expect(page).to have_text("Upload receipts from Claude or ChatGPT, or ask about your spending.")
      click_link "Set up HCB MCP"
    end

    expect(page).to have_css("#mcp:focus #mcp_server_url")
    expect(page).to have_no_css("#sidebar a[href='#{setup_path}']")
  end
end
