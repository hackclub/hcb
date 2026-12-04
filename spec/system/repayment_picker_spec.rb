# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Repayment picker", type: :system do
  let(:user) { create(:user) }
  let!(:source_event) { create(:event, :with_positive_balance, organizers: [user]) }
  let!(:destination_event) { create(:event, organizers: [user]) }

  before { sign_in(user) }

  it "filters the transactions to repay by a picked date range" do
    visit new_disbursement_path(source_event_id: source_event.slug, event_id: destination_event.slug)
    find("label", text: "Repayment").click
    click_on "repayment_picker_trigger"

    within("#repayment_picker") do
      find("input[aria-label='Start date']").fill_in(with: "2026-01-10")
      find("input[aria-label='End date']").fill_in(with: "2026-01-20")
      # A typed date is taken once the field is left
      find("input[aria-label='End date']").send_keys(:tab)
    end

    expect(page).to have_css("turbo-frame#repayable_transactions[src*='start=2026-01-10'][src*='end=2026-01-20']")
  end
end
