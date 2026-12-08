# frozen_string_literal: true

require "rails_helper"

# The period on a new contractor invoice has to fall within the contract.
RSpec.describe "Contractor invoice period", type: :system do
  let(:manager) { create(:user) }
  let(:event) { create(:event) }
  let(:position) do
    create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded,
                              start_date: Date.current - 1.month, end_date: Date.current + 1.month)
  end
  let(:start_input) { find("input[aria-label='Start date']") }
  let(:end_input) { find("input[aria-label='End date']") }

  def day_button(date)
    find("button[aria-label='#{date.strftime('%a %b %d %Y')}']")
  end

  def month_title
    find("[data-role=month-title]").text
  end

  # The modal and the calendar both slide in; clicks mid-slide land elsewhere
  def open_calendar
    start_input.click
    calendar = find("dialog[open] [role=dialog].menu__content")
    last = nil
    Timeout.timeout(5) do
      until (spot = calendar.evaluate_script("JSON.stringify(this.getBoundingClientRect())")) == last
        last = spot
        sleep 0.1
      end
    end
  end

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
    sign_in(manager)
    visit payroll_position_path(position)
    click_on "Upload invoice"
    expect(page).to have_css("input[aria-label='Start date']", wait: 10)
  end

  it "opens the calendar in the modal, limited to the contract" do
    open_calendar

    find("[aria-label='Previous month']").click until find("[aria-label='Previous month']").disabled?
    expect(month_title).to eq(position.start_date.strftime("%B %Y"))
    expect(day_button(position.start_date - 1.day)).to be_disabled if position.start_date.day > 1
    expect(day_button(position.start_date)).not_to be_disabled
  end

  it "fills both dates from two clicks and closes" do
    open_calendar
    day_button(Date.current).click
    expect(page).to have_css("[role=dialog].menu__content") # still picking the end
    day_button(Date.current).click

    expect(start_input.value).to eq(Date.current.iso8601)
    expect(end_input.value).to eq(Date.current.iso8601)
    expect(page).to have_no_css("[role=dialog].menu__content")
  end

  it "changes just the start when the start field is clicked again after picking a range" do
    # All in this month, which is inside the contract
    first, middle, last = [4, 9, 19].map { |offset| Date.current.beginning_of_month + offset }
    start_input.fill_in(with: first.iso8601) # the calendar goes to this month
    open_calendar
    day_button(first).click
    day_button(last).click
    expect(page).to have_no_css("[role=dialog].menu__content")

    # Focus never left the start field, so no focus event: the click reopens it
    open_calendar
    day_button(middle).click

    expect(start_input.value).to eq(middle.iso8601)
    expect(end_input.value).to eq(last.iso8601)
  end

  it "changes the start when the start field is clicked while the calendar is still open" do
    first, later = [4, 9].map { |offset| Date.current.beginning_of_month + offset }
    start_input.fill_in(with: first.iso8601) # the calendar goes to this month
    open_calendar
    day_button(first).click
    expect(page).to have_css("[role=dialog].menu__content") # on to the end

    start_input.click # still focused and open: no focus event, no reopen
    day_button(later).click

    expect(start_input.value).to eq(later.iso8601)
    expect(end_input.value).to eq("")
    expect(page).to have_css("[role=dialog].menu__content") # still waiting for an end
  end

  it "explains a typed date outside the contract" do
    start_input.fill_in(with: (position.start_date - 1.day).iso8601)

    expect(start_input.evaluate_script("this.validationMessage")).to eq("Pick a date on or after #{position.start_date.iso8601}.")
  end

  it "keeps a typed end that's before the start, with a message, until the start is fixed" do
    start_input.fill_in(with: Date.current.iso8601)
    end_input.fill_in(with: (Date.current - 2.days).iso8601)

    expect(start_input.value).to eq(Date.current.iso8601)
    expect(end_input.value).to eq((Date.current - 2.days).iso8601)
    expect(end_input.evaluate_script("this.validationMessage")).to eq("Pick an end date on or after #{Date.current.iso8601}.")
    expect(page).to have_css("input[aria-label='End date'][aria-invalid='true']")

    start_input.fill_in(with: (Date.current - 3.days).iso8601)

    expect(end_input.value).to eq((Date.current - 2.days).iso8601)
    expect(page).to have_css("input[aria-label='End date'][aria-invalid='false']")
    expect(end_input.evaluate_script("this.validationMessage")).to eq("")
  end

  it "doesn't point out an empty required date before it's submitted" do
    expect(page).to have_css("input[aria-label='Start date'][aria-invalid='false']:not([title])")
  end

  it "closes only the calendar on Escape" do
    start_input.click
    expect(page).to have_css("[role=dialog].menu__content")

    page.driver.browser.keyboard.type(:Escape)

    expect(page).to have_no_css("[role=dialog].menu__content")
    expect(page).to have_css("dialog[open]")
  end
end
