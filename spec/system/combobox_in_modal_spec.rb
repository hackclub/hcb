# frozen_string_literal: true

require "rails_helper"

# Modals scroll, so they clip anything absolutely positioned that overflows
# them. A combobox near the bottom of one has to show its whole list anyway.
RSpec.describe "A combobox in a modal", type: :system do
  let(:user) { create(:user) }

  before do
    6.times { |i| create(:event, name: "Org #{i}", organizers: [user]) }
    sign_in(user)
  end

  it "isn't clipped by the modal" do
    visit my_reimbursements_path
    execute_script("document.querySelector(\"[data-modal='create_reimbursement_report']\").click()")

    # Scaled while it opens, the modal anchors fixed elements inside it
    page.document.synchronize do
      scale = evaluate_script("getComputedStyle(document.getElementById('create_reimbursement_report')).scale")
      raise Capybara::ExpectationNotMet, "modal still opening" unless scale == "none"
    end

    within("#create_reimbursement_report") do
      find("[role=combobox]").click
      expect(page).to have_css("[role=option]", count: 6)
    end

    # Whatever    # Whatever's on top at the middle of the last option should be that option.
    covered = evaluate_script(<<~JS)
      (() => {
        const option = [...document.querySelectorAll("#create_reimbursement_report [role=option]")].at(-1)
        const rect = option.getBoundingClientRect()
        return !option.contains(document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2))
      })()
    JS
    expect(covered).to be(false)
  end
end
