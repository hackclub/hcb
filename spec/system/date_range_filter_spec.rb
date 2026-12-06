# frozen_string_literal: true

require "rails_helper"

# The date range picker in a filter menu (inline mode)
RSpec.describe "Date range filter", type: :system do
  let(:user) { create(:user) }
  let(:event) { create(:event) }

  before do
    create(:organizer_position, user:, event:, first_time: false)
    sign_in(user)
    # A search shows the filters even with nothing to list
    visit event_reimbursements_path(event, q: "lunch")
  end

  it "filters by typed dates" do
    find("button[aria-label='Add filters']").click
    find(".filter-menu__tab", text: /Date created/i).click
    find("input[name=created_after]").fill_in(with: "2026-01-05")
    find("input[name=created_before]").fill_in(with: "2026-02-10")
    click_on "Filter"

    expect(page).to have_current_path(/created_before=2026-02-10/, wait: 10)
    expect(page).to have_current_path(/created_after=2026-01-05/)
    expect(page).to have_current_path(/q=lunch/)
  end
end
