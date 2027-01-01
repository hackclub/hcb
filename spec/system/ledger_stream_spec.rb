# frozen_string_literal: true

require "rails_helper"

# The broadcasts travel over a real cable connection: ActionCable's test
# adapter records them and also delivers them, like the async adapter it's
# built on, to the browser connected to Capybara's server.
RSpec.describe "Live ledger", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event) }
  # Long enough for the 500ms the page waits for a burst to end, and the fetch
  let(:live) { 10 }

  before do
    create(:organizer_position, event:, user:)
    sign_in(user)
  end

  # refresh! derives memo, amount and status from transactions, which these
  # items don't have, so they're pinned with update_columns after mapping
  def mapped_item(memo, amount_cents:, datetime:, ledger: event.ledger)
    item = create(:ledger_item, custom_memo: memo)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(status: "settled", amount_cents:, ct_count: 1, datetime:)
    item
  end

  def row(item) = "tr[data-ledger-row='#{item.hashid}']"

  def memos = all("tbody tr .transaction__memo").map { |cell| cell.text.squish }

  def visit_ledger(**params)
    visit event_ledger_path(event, **params)
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
  end

  it "streams in an item as it's mapped onto the ledger, in date order" do
    mapped_item("Old snack", amount_cents: -1_00, datetime: 3.days.ago)
    mapped_item("Older snack", amount_cents: -2_00, datetime: 5.days.ago)
    visit_ledger

    newest = mapped_item("New snack", amount_cents: -3_00, datetime: 1.day.ago)
    middle = mapped_item("Middle snack", amount_cents: -4_00, datetime: 4.days.ago)

    expect(page).to have_css(row(newest), wait: live)
    expect(page).to have_css(row(middle), wait: live)
    expect(memos).to match([/New snack/, /Old snack/, /Middle snack/, /Older snack/])
  end

  it "redraws an item that changes and leaves the other rows alone" do
    lunch = mapped_item("Lunch", amount_cents: -12_00, datetime: 1.day.ago)
    coffee = mapped_item("Coffee", amount_cents: -4_00, datetime: 2.days.ago)
    visit_ledger

    # Stands in for what a person leaves on a row, like an open tag menu; a
    # morph would take an attribute the server didn't render back off
    page.execute_script("document.querySelector(arguments[0]).dataset.untouched = 'true'", row(coffee))

    lunch.update!(custom_memo: "Team lunch", memo: "Team lunch", amount_cents: -48_00)

    expect(page).to have_css(row(lunch), text: "Team lunch", wait: live)
    expect(page).to have_css(row(lunch), text: "-$48.00")
    expect(page).to have_css("#{row(coffee)}[data-untouched]")
  end

  it "takes away an item that moves to another organization" do
    lunch = mapped_item("Lunch", amount_cents: -12_00, datetime: 1.day.ago)
    coffee = mapped_item("Coffee", amount_cents: -4_00, datetime: 2.days.ago)
    visit_ledger
    expect(page).to have_css(row(lunch))

    Ledger::Mapping.map_primary!(ledger: create(:event).ledger, ledger_item: lunch, mapped_by: user)

    expect(page).to have_no_css(row(lunch), wait: live)
    expect(page).to have_css(row(coffee))
  end

  it "replaces the empty state with the first item" do
    visit_ledger
    expect(page).to have_text("This ledger has no items yet")

    first = mapped_item("First deposit", amount_cents: 100_00, datetime: 1.day.ago)

    expect(page).to have_css(row(first), wait: live)
    expect(page).to have_no_text("This ledger has no items yet")
  end

  it "keeps to the page's filters" do
    coffee = mapped_item("Coffee", amount_cents: -4_00, datetime: 2.days.ago)
    visit_ledger(q: "coffee")
    expect(page).to have_css(row(coffee))

    lunch = mapped_item("Lunch", amount_cents: -12_00, datetime: 1.day.ago)
    coffee.update!(custom_memo: "Iced coffee", memo: "Iced coffee")

    expect(page).to have_css(row(coffee), text: "Iced coffee", wait: live)
    expect(page).to have_no_css(row(lunch))
  end
end
