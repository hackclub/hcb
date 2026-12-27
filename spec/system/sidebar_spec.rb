# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mobile sidebar", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event, organizers: [user]) }

  before { sign_in(user) }

  it "closes when an item rendered after the sidebar connected is clicked" do
    page.driver.resize(390, 844)
    visit my_reimbursements_path
    find("[aria-label='Open navigation']").click
    expect(page).to have_css("[aria-label='Open navigation'][aria-expanded=true]")

    # Like the admin nav, which a Turbo Frame renders into the sidebar later.
    execute_script(<<~JS)
      document.getElementById("sidebar").insertAdjacentHTML("beforeend", '<button type="button" class="dock__item" id="late-item">Late</button>')
    JS
    find("#late-item").click

    expect(page).to have_css("[aria-label='Open navigation'][aria-expanded=false]")
  end
end
