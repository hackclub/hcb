# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Searching the admin sidebar", type: :system do
  let(:user) { create(:user, :make_admin) }
  let(:search) { find("input[data-admin-nav-search-target=input]") }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)

    # Admin layout pages throw "Identifier 'BK' has already been declared" under Cuprite. Re-calling
    # `driven_by :cuprite` keeps the session the shared hook already opened, so use a driver of our own.
    Capybara.register_driver(:cuprite_admin_nav_search) do |app|
      Capybara::Cuprite::Driver.new(
        app,
        window_size: [1400, 900],
        timeout: 15,
        process_timeout: 60,
        js_errors: false,
        url_whitelist: [/\Ahttp:\/\/127\.0\.0\.1:\d+\//],
      )
    end
    Capybara.current_driver = :cuprite_admin_nav_search
    allow_any_instance_of(ApplicationController).to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.day.from_now, verified: true))
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  def visible_links
    all("#admin_nav_links a.dock__item").map { |a| a.find(".flex-grow").text }
  end

  it "filters the links, follows the first match on Enter, and clears on Escape" do
    visit events_admin_index_path
    # Wait for the lazily loaded nav to replace the skeleton.
    expect(page).to have_css("turbo-frame#admin_nav[complete]")
    all_links = visible_links

    search.fill_in(with: "wire")
    expect(page).to have_css("#admin_nav_links a.dock__item", count: 2)
    expect(visible_links).to eq(["Wires", "Wire Lookup"])
    expect(page).to have_no_text("Resources")
    expect(page).to have_no_text("Organizations & People")

    # Matching a section name keeps its links.
    search.fill_in(with: "spending")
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
