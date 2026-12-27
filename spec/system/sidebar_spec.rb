# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mobile sidebar", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event, organizers: [user]) }

  before { sign_in(user) }

  it "keeps What's new inside the screen when the mobile viewport resizes" do
    page.driver.resize(400, 882)
    visit my_reimbursements_path
    find("[aria-label='Open navigation']").click
    expect(page).to have_css("#sidebar", style: { left: "0px" })
    find("#changelog-icon").click
    expect(page).to have_css(".blog-menu", style: { position: "fixed", width: "320px" })

    page.driver.resize(320, 300)
    expect(page).to have_css(".blog-menu") { |menu|
      panel = menu.evaluate_script("this.getBoundingClientRect().toJSON()")
      posts_bottom = menu.evaluate_script("this.querySelector('iframe').getBoundingClientRect().bottom")
      panel["left"].positive? && panel["right"] < 320 &&
        panel["top"].positive? && panel["bottom"] < 300 && posts_bottom <= panel["bottom"]
    }
    expect(page).to have_css("#sidebar:not([inert])")
    expect(page).to have_css("html", style: { overflow: "hidden" })

    # Tap outside both the drawer and the panel.
    page.driver.browser.mouse.click(x: 310, y: 280)
    expect(page).to have_no_css("html", style: { overflow: "hidden" })
    expect(page).to have_no_link("See all posts")
  end

  it "dismisses What's new when the desktop sidebar becomes a closed drawer" do
    visit my_reimbursements_path
    find("#changelog-icon").click
    expect(page).to have_link("See all posts")

    page.driver.resize(400, 882)
    expect(page).to have_css("#sidebar[inert]", visible: :all)
    expect(page).to have_no_link("See all posts")
  end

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
