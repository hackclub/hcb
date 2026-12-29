# frozen_string_literal: true

require "rails_helper"

# A contract has to start within the lead time, but can end after it.
RSpec.describe "Contractor position dates", type: :system do
  let_it_be(:manager) { create(:user) }
  let_it_be(:event) { create(:event) }
  let(:position) { create(:payroll_position, payee: create(:payee, event:)) }
  let(:start_max) { Date.current + Payroll::Position::MAX_START_LEAD_TIME }
  let(:start_input) { find("input[aria-label='Start date']") }
  let(:end_input) { find("input[aria-label='End date']") }

  def day_button(date)
    find("button[aria-label='#{date.strftime('%a %b %d %Y')}']")
  end

  def month_title
    find("[data-role=month-title]").text
  end

  def page_to(date)
    find("[aria-label='Next month']").click until month_title == date.strftime("%B %Y")
  end

  def focused_label
    page.evaluate_script("document.activeElement.getAttribute('aria-label')")
  end

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
    allow(Flipper).to receive(:enabled?).with(:contractors_2026_12_29, event).and_return(true)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
    sign_in(manager)
    visit edit_payroll_position_path(position)
  end

  it "won't take a start after the lead time" do
    start_input.fill_in(with: (start_max + 1.day).iso8601)

    expect(start_input.evaluate_script("this.validationMessage")).to eq("Pick a start date on or before #{start_max.iso8601}.")
  end

  it "only limits the start in the calendar" do
    start_input.fill_in(with: start_max.iso8601)
    start_input.send_keys(:tab) # on to the end, which the later start clears

    expect(day_button(start_max + 1.day)).not_to be_disabled
    day_button(start_max + 1.day).click

    start_input.click # from the start field, a click sets the start
    expect(day_button(start_max + 1.day)).to be_disabled
  end

  # ui.js focuses an .input-group's first input when the group is clicked
  it "keeps focus in the end field when it's clicked" do
    end_input.click

    expect(focused_label).to eq("End date")
  end

  context "with a contract ending past the lead time" do
    let(:position) do
      create(:payroll_position, payee: create(:payee, event:), start_date: Date.current, end_date: Date.current + 9.months)
    end

    it "changes just the end from the end field" do
      end_input.click
      page_to(position.end_date)
      expect(day_button(position.end_date)).not_to be_disabled

      new_end = Date.current + 4.months
      find("[aria-label='Previous month']").click until month_title == new_end.strftime("%B %Y")
      day_button(new_end).click

      expect(start_input.value).to eq(position.start_date.iso8601)
      expect(end_input.value).to eq(new_end.iso8601)
      expect(page).to have_no_css("[role=dialog].menu__content")

      click_on "Save changes"
      Timeout.timeout(10) { sleep 0.1 until position.reload.end_date == new_end }
      expect(position.start_date).to eq(Date.current)
    end
  end

  it "won't end on the start day or more than a year after it" do
    end_input.click
    find("[aria-label='Previous month']").click until month_title == position.start_date.strftime("%B %Y")

    expect(day_button(position.start_date)).to be_disabled
    latest_end = position.start_date + Payroll::Position::MAX_DURATION
    page_to(latest_end)
    expect(day_button(latest_end)).not_to be_disabled
    expect(day_button(latest_end + 1.day)).to be_disabled
  end

  it "explains a typed end that's too far out" do
    latest_end = position.start_date + Payroll::Position::MAX_DURATION
    end_input.fill_in(with: (latest_end + 1.day).iso8601)

    expect(end_input.evaluate_script("this.validationMessage")).to eq("Pick an end date on or before #{latest_end.iso8601}.")
  end

  it "pages one month at a time from the 31st" do
    jan_31 = Date.new(Date.current.year + 1, 1, 31)
    start_input.fill_in(with: jan_31.iso8601)
    expect(page).to have_css("[data-role=month-title]", text: "January #{jan_31.year}")

    find("[aria-label='Next month']").click

    expect(page).to have_css("[data-role=month-title]", text: "February #{jan_31.year}")
  end

  # The end can be a year after the start: no paging there from the start's month
  it "opens on the end's month from the end field, and pages from there" do
    end_input.click
    expect(month_title).to eq(position.end_date.strftime("%B %Y"))

    find("[aria-label='Next month']").click

    expect(page).to have_css("[data-role=month-title]", text: (position.end_date.beginning_of_month + 1.month).strftime("%B %Y"))
  end

  # The day picked as the start can't be the end, so it's disabled under the focus
  it "keeps keyboard focus in the calendar after a start is picked" do
    new_start = position.end_date + 1.month # after the end, which it clears
    start_input.fill_in(with: new_start.iso8601)
    start_input.send_keys(:down)
    expect(focused_label).to eq(new_start.strftime("%a %b %d %Y"))

    page.driver.browser.keyboard.type(:Enter)

    expect(end_input.value).to eq("")
    expect(focused_label).to eq((new_start + 1.day).strftime("%a %b %d %Y"))
    page.driver.browser.keyboard.type(:Enter)
    expect(end_input.value).to eq((new_start + 1.day).iso8601)
    expect(focused_label).to eq("Start date")
  end

  it "doesn't scroll the page when the calendar is opened with the keyboard" do
    page.driver.resize(1000, 500)
    start_input.evaluate_script("this.scrollIntoView()")
    start_input.click
    page.driver.browser.keyboard.type(:Escape)
    expect(page).to have_css("input[aria-label='Start date'][aria-expanded='false']")
    scrolled = page.evaluate_script("window.scrollY")
    expect(scrolled).to be > 0

    start_input.send_keys(:down)

    expect(focused_label).to eq(position.start_date.strftime("%a %b %d %Y"))
    expect(page.evaluate_script("window.scrollY")).to eq(scrolled)
  end
end
