# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Sideways scrollbar on wide admin tables", type: :system do
  let(:user) { create(:user, :make_auditor) }

  before do
    sign_in(user)
    # The async badges would otherwise call Airtable and other external services
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
    create_list(:user, 30)
    # Narrow and short, so the users table overflows both ways.
    page.driver.resize(900, 600)
  end

  def rect(selector)
    evaluate_script("(() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect(); return { top: r.top, bottom: r.bottom, left: r.left, right: r.right } })()").symbolize_keys
  end

  def scroll_left(selector)
    evaluate_script("document.querySelector(#{selector.to_json}).scrollLeft")
  end

  # Scroll events fire asynchronously, so wait for the other side to catch up.
  def expect_scroll_left(selector, value)
    page.document.synchronize do
      actual = scroll_left(selector)
      raise Capybara::ExpectationNotMet, "#{selector} scrollLeft was #{actual}" unless actual == value
    end
  end

  it "keeps a copy of the table's scrollbar on screen above the footer, in sync with the table" do
    visit users_admin_index_path
    expect(page).to have_css(".table-scroll.table-scroll--sticky-scrollbar")
    expect(page).to have_css(".table-scrollbar:not([hidden])", visible: :all)

    # At the top of the page, the table runs past the bottom of the viewport,
    # but its scrollbar copy sits on the viewport's bottom edge, right above the footer.
    viewport_height = evaluate_script("window.innerHeight")
    expect(rect(".table-scroll")[:bottom]).to be > viewport_height
    bar = rect(".table-scrollbar")
    footer = rect(".table-container > .table-footer")
    expect(footer[:bottom]).to be_within(1).of(viewport_height)
    expect(bar[:bottom]).to be_within(1).of(footer[:top])

    # The table's own scrollbar is hidden.
    expect(evaluate_script("getComputedStyle(document.querySelector('.table-scroll')).scrollbarWidth")).to eq("none")

    # Scrolling either one scrolls the other.
    execute_script("document.querySelector('.table-scrollbar').scrollLeft = 120")
    expect_scroll_left(".table-scroll", 120)

    execute_script("document.querySelector('.table-scroll').scrollLeft = 40")
    expect_scroll_left(".table-scrollbar", 40)
  end

  it "doesn't leave a dead copy behind when Back restores the page from Turbo's cache" do
    visit users_admin_index_path
    expect(page).to have_css(".table-scrollbar:not([hidden])", visible: :all)

    execute_script("Turbo.visit(arguments[0])", events_admin_index_path)
    expect(page).to have_current_path(events_admin_index_path)
    go_back

    expect(page).to have_current_path(users_admin_index_path)
    # The URL changes before Turbo renders the cached page, and the
    # organizations table has a copy of its own: wait for the users table.
    expect(page).to have_css(".table-scroll", text: user.email)
    expect(page).to have_css(".table-scrollbar", visible: :all, count: 1)
    execute_script("document.querySelector('.table-scrollbar').scrollLeft = 120")
    expect_scroll_left(".table-scroll", 120)
  end

  it "pins the actions column, except on phones where it would cover the table" do
    visit users_admin_index_path
    expect(rect("tbody td:last-child")[:right]).to be <= 900

    page.driver.resize(390, 800)
    expect(rect("tbody td:last-child")[:left]).to be > 390
  end

  it "doesn't show the copy when the table fits" do
    page.driver.resize(2400, 600)
    visit users_admin_index_path
    expect(page).to have_css(".table-scroll.table-scroll--sticky-scrollbar")
    expect(page).to have_css(".table-scrollbar[hidden]", visible: :all)
  end
end
