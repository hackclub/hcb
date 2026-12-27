# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Searching the admin sidebar", type: :system do
  let_it_be(:user) { create(:user, :make_admin) }
  let(:search) { find("input[data-admin-nav-search-target=input]") }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    sign_in(user)
  end

  def visible_links
    all("#admin_nav_links a.dock__item").map { |a| a.find(".dock__item-label").text }
  end

  it "filters the links, follows the first match on Enter, and clears on Escape" do
    visit events_admin_index_path
    # Wait for the lazily loaded nav to replace the skeleton.
    expect(page).to have_css("turbo-frame#admin_nav[complete]")
    all_links = visible_links

    # Enter does nothing until there's a query. The controller clicks the link
    # synchronously, so count clicks rather than wait on a navigation.
    page.execute_script(<<~JS)
      window.navLinkClicks = 0
      document.addEventListener("click", (event) => {
        if (event.target.closest("#admin_nav_links a")) window.navLinkClicks++
      }, true)
    JS
    search.send_keys(:enter)
    expect(page.evaluate_script("window.navLinkClicks")).to eq(0)

    search.fill_in(with: "wire")
    expect(page).to have_css("#admin_nav_links a.dock__item", count: 2)
    expect(visible_links).to eq(["Wires", "Wire Lookup"])
    expect(page).to have_no_text("Resources")
    expect(page).to have_no_text("Organizations & People")

    # Matching a section name keeps its links.
    search.fill_in(with: "expenses")
    expect(visible_links).to include("ACH Transfers", "Checks", "Payments")

    search.fill_in(with: "zzz")
    expect(page).to have_text("No matching pages")
    expect(visible_links).to be_empty

    search.send_keys(:escape)
    expect(search.value).to eq("")
    expect(page).to have_no_text("No matching pages")
    expect(visible_links).to eq(all_links)

    # Shift+/ focuses the search, but not while typing in another field.
    # Cuprite sends the "?" character as its own event after keydown, so it would land in the newly
    # focused field. Browsers drop it once keydown is cancelled, so dispatch keydown on its own.
    canceled = page.evaluate_script(<<~JS)
      !document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "?", shiftKey: true, bubbles: true, cancelable: true }))
    JS
    expect(canceled).to be(true)
    expect(page).to have_css("input[data-admin-nav-search-target=input]:focus")

    page.execute_script(<<~JS)
      const other = document.createElement("input")
      other.id = "other-input"
      document.querySelector("#main").prepend(other)
    JS
    find("#other-input").send_keys("?")
    expect(find("#other-input").value).to eq("?")
    expect(page).to have_css("#other-input:focus")

    search.fill_in(with: "ledger items")
    search.send_keys(:enter)
    expect(page).to have_current_path(ledger_items_admin_index_path, ignore_query: true)
  end
end
