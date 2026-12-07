# frozen_string_literal: true

require "rails_helper"

# The period on a contractor's invoice is a date range picker in popover mode,
# inside a form: a typed date that can't be used stays put, with a message.
RSpec.describe "Contractor invoice period", type: :system do
  let(:manager) { create(:user) }
  let(:event) { create(:event) }
  let(:position) { create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded) }

  def message_on(field)
    find_field(field).evaluate_script("this.validationMessage")
  end

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)

    sign_in(manager)
    visit payroll_position_path(position)
    click_on "Upload invoice"
  end

  it "keeps an end typed before the start, until the start is fixed" do
    first_day = position.start_date

    fill_in "payroll_invoice_start_date", with: (first_day + 10).iso8601
    fill_in "payroll_invoice_end_date", with: (first_day + 5).iso8601
    find_field("payroll_invoice_name").click # leaves the end

    expect(page).to have_field("payroll_invoice_start_date", with: (first_day + 10).iso8601)
    expect(page).to have_field("payroll_invoice_end_date", with: (first_day + 5).iso8601)
    expect(message_on("payroll_invoice_end_date")).to eq("Pick an end date on or after #{(first_day + 10).iso8601}.")

    fill_in "payroll_invoice_start_date", with: (first_day + 1).iso8601
    find_field("payroll_invoice_name").click

    expect(page).to have_field("payroll_invoice_end_date", with: (first_day + 5).iso8601)
    expect(message_on("payroll_invoice_end_date")).to eq("")
  end

  it "keeps a date outside the contract, with a message" do
    fill_in "payroll_invoice_start_date", with: (position.start_date - 1).iso8601
    find_field("payroll_invoice_name").click

    expect(page).to have_field("payroll_invoice_start_date", with: (position.start_date - 1).iso8601)
    expect(message_on("payroll_invoice_start_date")).to eq("Pick a date on or after #{position.start_date.iso8601}.")
  end
end
