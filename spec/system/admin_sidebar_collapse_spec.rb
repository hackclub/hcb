# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Collapsing the admin sidebar", type: :system do
  let_it_be(:user) { create(:user, :make_admin) }
  let(:main) { find("main.admin-app") }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    sign_in(user)
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  def move_mouse(x:, y: 450)
    page.driver.browser.mouse.move(x:, y:)
  end

  def hover_left_edge = move_mouse(x: 2)

  # Clicks land on coordinates, so let the sidebar finish sliding in first.
  def wait_for_sidebar_in_place
    page.document.synchronize do
      left = page.evaluate_script("document.getElementById('sidebar').getBoundingClientRect().left")
      raise Capybara::ExpectationNotMet, "sidebar still sliding" unless left.zero?
    end
  end

  def leave_sidebar = move_mouse(x: 900)

  # Shortens the controller's peek delays (ms) on the current page, so the specs that wait them out stay quick.
  def set_delays(peek: 150, unpeek: 50)
    page.execute_script(<<~JS, peek, unpeek)
      const main = document.querySelector("main.admin-app")
      main.dataset.adminSidebarPeekDelayValue = arguments[0]
      main.dataset.adminSidebarUnpeekDelayValue = arguments[1]
    JS
  end

  # Sleeps past the controller's `peek` or `unpeek` delay, as set on the page, to check nothing happened after it.
  def wait_past_delay(name)
    sleep((main["data-admin-sidebar-#{name}-delay-value"].to_i + 100) / 1000.0)
  end

  it "collapses, peeks on hover, and remembers the choice across pages" do
    visit events_admin_index_path
    expect(page).to have_no_css(".admin-app__expand", visible: true)

    find("[data-admin-sidebar-target=collapseButton]").click
    expect(main[:class]).to include("admin-app--sidebar-collapsed")
    expect(page).to have_css(".admin-app__expand", visible: true)
    expect(page).to have_css("#sidebar", visible: :hidden)

    hover_left_edge
    expect(page).to have_css("main.admin-app--sidebar-peek")
    expect(page).to have_css("#sidebar", visible: true)
    expect(page).to have_css("[data-admin-sidebar-target=collapseButton][aria-label='Keep sidebar open']")

    leave_sidebar
    expect(page).to have_no_css("main.admin-app--sidebar-peek")
    expect(page).to have_css("#sidebar", visible: :hidden)

    visit users_admin_index_path
    expect(main[:class]).to include("admin-app--sidebar-collapsed")

    find(".admin-app__expand").click
    expect(main[:class]).not_to include("admin-app--sidebar-collapsed")

    visit events_admin_index_path
    expect(main[:class]).not_to include("admin-app--sidebar-collapsed")
  end

  it "pins the sidebar open from a peek" do
    page.driver.set_cookie("admin_sidebar_collapsed", "1")
    visit events_admin_index_path

    hover_left_edge
    expect(page).to have_css("main.admin-app--sidebar-peek")
    wait_for_sidebar_in_place
    find("[data-admin-sidebar-target=collapseButton]").click

    expect(main[:class]).not_to include("admin-app--sidebar-collapsed")
    expect(main[:class]).not_to include("admin-app--sidebar-peek")
    expect(page).to have_css("[data-admin-sidebar-target=collapseButton][aria-label='Hide sidebar']")
  end

  it "hides a peek once the pointer leaves, even after clicking something in it" do
    page.driver.set_cookie("admin_sidebar_collapsed", "1")
    visit events_admin_index_path
    expect(page).to have_css("turbo-frame#admin_nav[complete]", visible: :all)

    hover_left_edge
    expect(page).to have_css("main.admin-app--sidebar-peek")
    wait_for_sidebar_in_place
    first("#admin_nav summary").click # takes focus

    leave_sidebar
    expect(page).to have_no_css("main.admin-app--sidebar-peek")
  end

  it "doesn't bring back a peek or a stale collapsed state from Turbo's cache" do
    page.driver.set_cookie("admin_sidebar_collapsed", "1")
    visit events_admin_index_path
    expect(page).to have_css("turbo-frame#admin_nav[complete]", visible: :all)

    hover_left_edge
    expect(page).to have_css("main.admin-app--sidebar-peek")
    wait_for_sidebar_in_place
    find("#sidebar a.dock__item", text: "Home").click
    expect(page).to have_current_path(home_admin_index_path)

    # Pin the sidebar open here, then go back to the cached, collapsed page.
    hover_left_edge
    expect(page).to have_css("main.admin-app--sidebar-peek")
    wait_for_sidebar_in_place
    find("[data-admin-sidebar-target=collapseButton]").click
    expect(main[:class]).not_to include("admin-app--sidebar-collapsed")

    page.go_back
    expect(page).to have_current_path(events_admin_index_path)
    expect(page).to have_no_css("main.admin-app--sidebar-peek")
    expect(page).to have_no_css("main.admin-app--sidebar-collapsed")
    expect(page).to have_css("[data-admin-sidebar-target=collapseButton][aria-expanded=true]")
  end

  it "moves focus to the expand button when ` hides the sidebar from inside it" do
    visit events_admin_index_path
    expect(page).to have_css("[data-admin-sidebar-target=collapseButton][aria-expanded=true]")

    page.execute_script(<<~JS)
      const home = [...document.querySelectorAll("#sidebar a.dock__item")].find(a => a.textContent.trim() == "Home")
      home.focus()
      home.dispatchEvent(new KeyboardEvent("keydown", { key: "`", bubbles: true, cancelable: true }))
    JS
    expect(page).to have_css("main.admin-app--sidebar-collapsed")
    expect(page).to have_css(".admin-app__expand:focus")
    expect(page).to have_css(".admin-app__expand[aria-expanded=false]")
  end

  it "doesn't peek when the pointer only sweeps past the edge" do
    page.driver.set_cookie("admin_sidebar_collapsed", "1")
    visit events_admin_index_path
    set_delays

    hover_left_edge
    leave_sidebar
    wait_past_delay(:peek)

    expect(main[:class]).not_to include("admin-app--sidebar-peek")
  end

  it "toggles with the backtick key, except while typing" do
    visit events_admin_index_path
    # The nav frame finishing its load clears any tooltip, so let it land before hovering.
    expect(page).to have_css("turbo-frame#admin_nav[complete]", visible: :all)

    find("[data-admin-sidebar-target=collapseButton]").hover
    expect(page).to have_css("#tooltip-container.active", text: "Hide sidebar")
    expect(page).to have_css("#tooltip-container kbd.tooltip__key", text: "`")

    find("body").send_keys("`")
    expect(page).to have_css("main.admin-app--sidebar-collapsed")

    find("body").send_keys("`")
    expect(page).to have_no_css("main.admin-app--sidebar-collapsed")

    # The sidebar's search lets ` through while it's empty, since it's focused on the homepage's load.
    search = find("input[data-admin-nav-search-target=input]")
    search.send_keys("`")
    expect(page).to have_css("main.admin-app--sidebar-collapsed")
    find("body").send_keys("`")
    expect(page).to have_no_css("main.admin-app--sidebar-collapsed")

    search.send_keys("a`")
    expect(search.value).to eq("a`")
    expect(page).to have_no_css("main.admin-app--sidebar-collapsed")
  end

  it "focuses the sidebar's search on the admin homepage, unless the sidebar is collapsed" do
    visit admin_index_path
    expect(page).to have_css("input[data-admin-nav-search-target=input]:focus")

    visit events_admin_index_path
    expect(page).to have_css("turbo-frame#admin_nav[complete]")
    expect(page).to have_no_css("input[data-admin-nav-search-target=input]:focus")

    page.driver.set_cookie("admin_sidebar_collapsed", "1")
    visit admin_index_path
    expect(page).to have_css("main.admin-app--sidebar-collapsed")
    expect(page).to have_no_css("input[data-admin-nav-search-target=input]:focus")
    expect(main[:class]).not_to include("admin-app--sidebar-peek")
  end

  it "peeks the collapsed sidebar to focus its search with Shift+/" do
    visit events_admin_index_path
    find("[data-admin-sidebar-target=collapseButton]").click
    expect(page).to have_css("main.admin-app--sidebar-collapsed")
    leave_sidebar

    # Dispatched directly: Cuprite would also type the "?" into the newly focused field.
    page.execute_script(<<~JS)
      document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "?", shiftKey: true, bubbles: true, cancelable: true }))
    JS
    expect(page).to have_css("main.admin-app--sidebar-peek")
    expect(page).to have_css("input[data-admin-nav-search-target=input]:focus")
    set_delays

    # Stays out while the search has focus, even with the pointer over the page or out of the window.
    leave_sidebar
    page.execute_script("document.documentElement.dispatchEvent(new MouseEvent('mouseleave'))")
    wait_past_delay(:unpeek)
    expect(page).to have_css("main.admin-app--sidebar-peek")

    page.execute_script("document.activeElement.blur()")
    leave_sidebar
    expect(page).to have_no_css("main.admin-app--sidebar-peek")
    expect(page).to have_css("main.admin-app--sidebar-collapsed")
  end

  it "closes a peek with Escape and hands focus back to the expand button" do
    visit events_admin_index_path
    find("[data-admin-sidebar-target=collapseButton]").click
    expect(page).to have_css("main.admin-app--sidebar-collapsed")
    leave_sidebar

    page.execute_script(<<~JS)
      document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "?", shiftKey: true, bubbles: true, cancelable: true }))
    JS
    expect(page).to have_css("input[data-admin-nav-search-target=input]:focus")

    page.execute_script(<<~JS)
      document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }))
    JS
    expect(page).to have_no_css("main.admin-app--sidebar-peek")
    expect(page).to have_css(".admin-app__expand:focus")
  end

  it "closes a peek when focus is tabbed out of it" do
    visit events_admin_index_path
    find("[data-admin-sidebar-target=collapseButton]").click
    leave_sidebar

    page.execute_script(<<~JS)
      document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "?", shiftKey: true, bubbles: true, cancelable: true }))
    JS
    expect(page).to have_css("main.admin-app--sidebar-peek")

    page.execute_script("document.querySelector('.admin-app__content a[href]').focus()")
    expect(page).to have_no_css("main.admin-app--sidebar-peek")
  end

  it "doesn't peek on narrow screens" do
    page.driver.set_cookie("admin_sidebar_collapsed", "1")
    page.driver.resize(800, 900)
    visit events_admin_index_path
    set_delays

    expect(page).to have_no_css(".admin-app__expand", visible: true)
    hover_left_edge
    wait_past_delay(:peek)
    expect(main[:class]).not_to include("admin-app--sidebar-peek")
  end
end
