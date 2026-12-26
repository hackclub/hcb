# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Transaction filter menu", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event, :with_positive_balance) }

  def open_filter_menu
    find("button[aria-label='Add filter']").click
    # The menu slides in for 150ms. Its tab buttons are 24px tall, so a click
    # aimed while it still moves can land between them
    expect(page).to have_css(".menu__content", style: { transform: "matrix(1, 0, 0, 1, 0, 0)" })
  end

  before_all do
    create(:canonical_event_mapping, event:, canonical_transaction: create(:canonical_transaction, amount_cents: 1_000, memo: "SMALL COFFEE"))
    create(:organizer_position_invite, :accepted, event:, user:)
  end

  before do
    sign_in(user)
    visit event_transactions_path(event)
    click_on "No thanks, bring me straight to HCB"
    # The overlay fades out over a second and intercepts clicks until it is gone
    expect(page).to have_no_css(".welcome")
    open_filter_menu
  end

  it "shows only the selected tab's panel and highlights its button" do
    expect(page).to have_css("button#user.active")
    expect(page).to have_no_button("Filter transactions")

    click_on "Amount"

    expect(page).to have_css("button#amount.active")
    expect(page).to have_no_css("button#user.active")
    expect(page).to have_button("Filter transactions")
  end

  it "opens a tab instead of a blank pane on a subledger filtered by type" do
    visit event_transactions_path(event, subledger: "true", type: "card_charge")
    open_filter_menu

    # The event has no tags, so the User tab opens
    expect(page).to have_css("button#user.active")
    expect(page).to have_no_css("button#type", visible: :all)
    expect(page).to have_no_css("[data-tabs-target='tab']#type", visible: :all)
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

  it "filters the ledger by a date range typed into the menu" do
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

  def day_button(date)
    find("button[aria-label='#{date.strftime('%a %b %d %Y')}']")
  end

  it "filters the ledger by days picked on the calendar" do
    click_on "Date"
    # The browser's month, which isn't always the server's
    first_of_month = Date.strptime(page.evaluate_script("(d => `${d.getFullYear()}-${d.getMonth() + 1}-1`)(new Date())"), "%Y-%m-%d")

    day_button(first_of_month).click
    day_button(first_of_month + 1).click

    expect(page).to have_css("button[aria-pressed='true']", count: 2)
    expect(page).to have_field("start", with: first_of_month.iso8601)
    expect(page).to have_field("end", with: (first_of_month + 1).iso8601)
    click_on "Filter transactions"

    expect(page).to have_current_path(/start=#{first_of_month.iso8601}/)
    expect(page).to have_current_path(/end=#{(first_of_month + 1).iso8601}/)
  end

  it "keeps a half-typed date with a message instead of submitting it on Enter" do
    click_on "Date"

    fill_in "start", with: "2020-01-0"
    find_field("start").send_keys(:enter)

    expect(page).to have_current_path(event_transactions_path(event))
    expect(page).to have_field("start", with: "2020-01-0")
    expect(find_field("start").evaluate_script("this.validationMessage")).to eq("Enter a date as YYYY-MM-DD.")
    expect(find_field("start").evaluate_script("this.form.checkValidity()")).to be(false)
  end

  it "keeps an end date before the start with a message instead of submitting it on Enter" do
    click_on "Date"

    fill_in "start", with: "2024-05-01"
    fill_in "end", with: "2024-04-01"
    find_field("end").send_keys(:enter)

    expect(page).to have_current_path(event_transactions_path(event))
    expect(page).to have_field("start", with: "2024-05-01")
    expect(page).to have_field("end", with: "2024-04-01")
    expect(find_field("end").evaluate_script("this.validationMessage")).to eq("Pick an end date on or after 2024-05-01.")
    expect(find_field("end").evaluate_script("this.form.checkValidity()")).to be(false)
    expect(page).to have_css("[data-role=error]", text: "Pick an end date on or after 2024-05-01.")
  end

  it "keeps the end with a message when a later start is typed after it" do
    click_on "Date"

    fill_in "end", with: "2024-05-01"
    fill_in "start", with: "2024-05-10"
    click_on "Filter transactions"

    expect(page).to have_current_path(event_transactions_path(event))
    expect(page).to have_field("end", with: "2024-05-01")
    expect(page).to have_css("input[name='end'][aria-invalid='true']")
    expect(find_field("end").evaluate_script("this.validationMessage")).to eq("Pick an end date on or after 2024-05-10.")
    expect(find_field("end").evaluate_script("this.form.checkValidity()")).to be(false)
  end

  it "uses a kept end again once the start is fixed" do
    click_on "Date"

    fill_in "start", with: "2024-05-10"
    fill_in "end", with: "2024-05-01"
    fill_in "start", with: "2024-04-29"
    find_field("end").click # leaves the start

    expect(page).to have_css("input[name='end'][aria-invalid='false']")
    # The calendar shows the range again: its three days
    expect(page).to have_css("[data-role=weeks] button.bg-info", count: 3)
    click_on "Filter transactions"

    expect(page).to have_current_path(/start=2024-04-29/)
    expect(page).to have_current_path(/end=2024-05-01/)
  end

  it "opens on the month of a filter with only an end, and keeps it when a start is picked" do
    visit event_transactions_path(event, end: "2020-01-31")
    open_filter_menu

    expect(page).to have_text("January 2020")
    day_button(Date.new(2020, 1, 30)).click

    expect(page).to have_field("start", with: "2020-01-30")
    expect(page).to have_field("end", with: "2020-01-31")
  end

  it "prefills the menu with the range already applied" do
    visit event_transactions_path(event, start: "2020-01-01", end: "2020-01-31")
    open_filter_menu

    # The Date tab opens first when a date filter is applied
    expect(page).to have_field("start", with: "2020-01-01")
    expect(page).to have_field("end", with: "2020-01-31")
    expect(page).to have_text("January 2020")
  end

  it "shows the unfiltered ledger again on Back after a popover was opened and closed" do
    page.driver.browser.keyboard.type(:escape) # closes the menu the setup opened
    click_on "TEST DONATION"
    expect(page).to have_css("#shared_popover", style: { translate: "none", opacity: "1" })
    find("#shared_popover .modal__close").click
    expect(page).to have_no_css("#shared_popover[open]", visible: :all)
    expect(page).to have_current_path(event_transactions_path(event))

    open_filter_menu
    click_on "Amount"
    fill_in "minimum_amount", with: "500"
    click_on "Filter transactions"
    expect(page).to have_no_text("SMALL COFFEE")

    go_back

    expect(page).to have_current_path(event_transactions_path(event))
    expect(page).to have_text("SMALL COFFEE")
  end
end
