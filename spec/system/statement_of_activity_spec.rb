# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Statement of activity", type: :system do
  let(:event) { create(:event, :with_positive_balance) }

  before do
    sign_in(create(:user, :make_admin))
    visit event_statement_of_activity_path(event, start: "2026-01-01", end: "2026-01-31")
  end

  it "reloads for a new range once both dates are picked" do
    find("input[aria-label='Start date']").click
    within("[role=dialog][aria-label='Choose dates']") do
      find("button[aria-label='Sat Jan 10 2026']").click
      # Halfway through a range: nothing to submit yet
      expect(page).to have_current_path(/start=2026-01-01/)
      find("button[aria-label='Tue Jan 20 2026']").click
    end

    expect(page).to have_current_path(/start=2026-01-10/)
    expect(page).to have_current_path(/end=2026-01-20/)
    expect(page).to have_text("From January 10, 2026 to January 20, 2026")
  end
end
