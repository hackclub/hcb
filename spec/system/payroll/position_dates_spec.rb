# frozen_string_literal: true

require "rails_helper"

# A contract has to start within the lead time, but can end after it.
RSpec.describe "Contractor position dates", type: :system do
  let(:manager) { create(:user) }
  let(:event) { create(:event) }
  let(:position) { create(:payroll_position, payee: create(:payee, event:)) }
  let(:start_max) { Date.current + Payroll::Position::MAX_START_LEAD_TIME }
  let(:start_input) { find("input[aria-label='Start date']") }

  def day_button(date)
    find("button[aria-label='#{date.strftime('%a %b %d %Y')}']")
  end

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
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

    start_input.click # a new range, so the next click is a start
    expect(day_button(start_max + 1.day)).to be_disabled
  end
end
