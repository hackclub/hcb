# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Transaction filter menu", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, :with_positive_balance) }

  before do
    create(:canonical_event_mapping, event:, canonical_transaction: create(:canonical_transaction, amount_cents: 1_000, memo: "SMALL COFFEE"))
    create(:organizer_position_invite, :accepted, event:, user:)

    sign_in(user)
    visit event_transactions_path(event)
    click_on "No thanks, bring me straight to HCB"
    # The overlay fades out over a second and intercepts clicks until it is gone
    expect(page).to have_no_css(".welcome")
    find("button[aria-label='Add filter']").click
  end

  it "shows only the selected tab's panel and highlights its button" do
    expect(page).to have_css("button#user.active")
    expect(page).to have_no_button("Filter transactions")

    click_on "Amount"

    expect(page).to have_css("button#amount.active")
    expect(page).to have_no_css("button#user.active")
    expect(page).to have_button("Filter transactions")
  end

  it "filters the ledger by a minimum amount entered in the menu" do
    expect(page).to have_text("SMALL COFFEE")
    click_on "Amount"

    fill_in "minimum_amount", with: "500"
    click_on "Filter transactions"

    expect(page).to have_current_path(/minimum_amount=500\.00/)
    expect(page).to have_text("TEST DONATION")
    expect(page).to have_no_text("SMALL COFFEE")
  end

  it "filters the ledger by a date range from the calendar in the menu" do
    click_on "Date"

    # Inline: the menu is the popover, so the calendar shows without focusing a field
    expect(page).to have_css("button[aria-label='Previous month']")
    fill_in "start", with: "2020-01-01"
    fill_in "end", with: "2020-01-31"
    click_on "Filter transactions"

    expect(page).to have_current_path(/start=2020-01-01/)
    expect(page).to have_current_path(/end=2020-01-31/)
    expect(page).to have_no_text("SMALL COFFEE")
  end

  it "shows the unfiltered ledger again on Back after a popover was opened and closed" do
    page.driver.browser.keyboard.type(:escape) # closes the menu the setup opened
    click_on "TEST DONATION"
    expect(page).to have_css("#shared_popover", style: { translate: "none", opacity: "1" })
    find("#shared_popover .modal__close").click
    expect(page).to have_no_css("#shared_popover[open]", visible: :all)
    expect(page).to have_current_path(event_transactions_path(event))

    find("button[aria-label='Add filter']").click
    click_on "Amount"
    fill_in "minimum_amount", with: "500"
    click_on "Filter transactions"
    expect(page).to have_no_text("SMALL COFFEE")

    go_back

    expect(page).to have_current_path(event_transactions_path(event))
    expect(page).to have_text("SMALL COFFEE")
  end
end
