# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Pinning admin pages to the admin homepage", type: :system do
  let(:user) { create(:user, :make_auditor) }

  let(:pinned_section) { find("main section[data-admin-pins-target=pinnedSection]", visible: :all) }
  let(:pinned_grid) { "turbo-frame#admin_pinned_cards .admin-pinned-grid" }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    sign_in(user)
    # The async badges would otherwise call Airtable and other external services
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  def sidebar_pin(pin_id)
    find("#sidebar [data-admin-pins-id-param=#{pin_id}]", visible: :all)
  end

  def pinned_card_ids
    all("#{pinned_grid} > div", visible: :all).map { |card| card[:id].delete_prefix("pinned-") }
  end

  # The pin on a pinned tile only shows on hover
  def unpin_tile(card_id)
    find("#{pinned_grid} #pinned-#{card_id}").hover
    find("#{pinned_grid} #pinned-#{card_id} [data-admin-pins-target=pin]").click
  end

  def open_sidebar_section(name)
    find("#sidebar summary", text: name).click
  end

  it "pins sidebar links and tools to the homepage, and unpins them from either place" do
    visit admin_index_path
    expect(page).to have_css("#sidebar turbo-frame#admin_nav[complete]", visible: :all)
    expect(pinned_section).not_to be_visible

    open_sidebar_section("Ledger")
    link = find("#sidebar a.dock__item", text: "Pending Ledger")
    expect(sidebar_pin("card-pending-ledger")[:class]).to include("opacity-0")
    link.hover
    page.document.synchronize do
      opacity = page.evaluate_script("getComputedStyle(document.querySelector('#sidebar [data-admin-pins-id-param=card-pending-ledger]')).opacity")
      raise Capybara::ExpectationNotMet, "pin icon not shown on hover (opacity #{opacity})" unless opacity == "1"
    end

    sidebar_pin("card-pending-ledger").click
    expect(page).to have_current_path(admin_index_path) # the click didn't follow the link
    expect(sidebar_pin("card-pending-ledger")["aria-pressed"]).to eq("true")
    expect(page).to have_css("#{pinned_grid} #pinned-card-pending-ledger")

    sidebar_pin("card-flipper").click
    open_sidebar_section("Old tools")
    sidebar_pin("card-pvsa").click # a tool outside the sidebar's nav
    expect(page).to have_css("#{pinned_grid} #pinned-card-pvsa")
    expect(pinned_card_ids).to eq(%w[card-pending-ledger card-flipper card-pvsa])

    # Unpinning from the homepage updates the sidebar too
    unpin_tile("card-pending-ledger")
    expect(page).to have_no_css("#{pinned_grid} #pinned-card-pending-ledger")
    expect(sidebar_pin("card-pending-ledger")["aria-pressed"]).to eq("false")

    # Pins are kept across pages, and the sidebar shows them anywhere
    visit events_admin_index_path
    expect(sidebar_pin("card-flipper")["aria-pressed"]).to eq("true")
    sidebar_pin("card-flipper").click

    visit admin_index_path
    expect(page).to have_css("#{pinned_grid} #pinned-card-pvsa")
    expect(pinned_card_ids).to eq(%w[card-pvsa])

    unpin_tile("card-pvsa")
    expect(page).to have_css("main section[data-admin-pins-target=pinnedSection]", visible: :hidden)
  end

  it "pins and unpins from the keyboard" do
    visit admin_index_path
    expect(page).to have_css("#sidebar turbo-frame#admin_nav[complete]", visible: :all)
    open_sidebar_section("Ledger")

    pin = sidebar_pin("card-pending-ledger")
    expect(pin[:role]).to eq("button")
    expect(pin[:tabindex]).to eq("0")
    expect(pin["aria-hidden"]).to be_nil
    expect(pin["aria-label"]).to eq("Pin to the admin homepage")
    expect(pin["aria-pressed"]).to eq("false")

    # Tab from the link onto its pin; the pin shows once focused
    find("#sidebar a.dock__item", text: "Pending Ledger").execute_script("this.focus()")
    page.driver.browser.keyboard.type(:Tab)
    expect(page.evaluate_script("document.activeElement.dataset.adminPinsIdParam")).to eq("card-pending-ledger")
    page.document.synchronize do # once its opacity transition ends
      opacity = page.evaluate_script("getComputedStyle(document.activeElement).opacity")
      raise Capybara::ExpectationNotMet, "focused pin not shown (opacity #{opacity})" unless opacity == "1"
    end

    page.driver.browser.keyboard.type(:Enter)
    expect(page).to have_css("#{pinned_grid} #pinned-card-pending-ledger")
    expect(page).to have_current_path(admin_index_path) # Enter didn't follow the link
    expect(sidebar_pin("card-pending-ledger")["aria-pressed"]).to eq("true")

    page.driver.browser.keyboard.type(:Space)
    expect(page).to have_css("main section[data-admin-pins-target=pinnedSection]", visible: :hidden)
    expect(sidebar_pin("card-pending-ledger")["aria-pressed"]).to eq("false")
    expect(page).to have_current_path(admin_index_path)
  end

  it "keeps pins made on the old admin tools cards, including renamed ones" do
    visit admin_index_path
    # Alpine's $persist stored pins under this key, JSON-encoded.
    page.execute_script(<<~JS)
      localStorage.setItem("_x_pinned_cards", JSON.stringify([
        { id: "card-common-docs", old_grid_id: "other-grid" },
        { id: "card-ledger", old_grid_id: "task-grid" },
        { id: "card-removed-since", old_grid_id: "other-grid" },
      ]))
    JS
    refresh

    expect(page).to have_css("#{pinned_grid} #pinned-card-ledger")
    expect(pinned_card_ids).to eq(%w[card-common-documents card-ledger])
    expect(sidebar_pin("card-common-documents")["aria-pressed"]).to eq("true")
  end

  it "moves pins on renamed sidebar links over" do
    visit admin_index_path
    page.execute_script(%(localStorage.setItem("_x_pinned_cards", JSON.stringify([{ id: "card-feature-flags" }]))))
    refresh

    expect(page).to have_css("#{pinned_grid} #pinned-card-flipper")
    expect(sidebar_pin("card-flipper")["aria-pressed"]).to eq("true")
  end

  it "no longer shows admin tools on the user home page" do
    visit root_path
    expect(page).to have_no_css("[data-admin-pins-target]", visible: :all)
    expect(page).to have_no_css("turbo-frame#admin_tools", visible: :all)
  end

  describe "in the user sidebar" do
    def pin_on_admin_homepage
      visit admin_index_path
      page.execute_script(%(localStorage.setItem("_x_pinned_cards", JSON.stringify([{ id: "card-pending-ledger" }, { id: "card-flipper" }]))))
      refresh # the controller mirrors the pins into the cookie
      expect(page).to have_css("#{pinned_grid} #pinned-card-flipper")
    end

    it "lists the pinned pages under Admin, above a divider" do
      pin_on_admin_homepage

      visit root_path
      expect(all("nav.dock a[data-admin-pin]").map { |link| link["data-admin-pin"] }).to eq(%w[card-pending-ledger card-flipper])
      # One admin box holds the Admin link and its pins
      expect(page).to have_css("nav.dock .admin-tools > a[href='#{home_admin_index_path}'] ~ a[data-admin-pin]")
      expect(page).to have_css("nav.dock .admin-tools", count: 1)
      expect(page).to have_css("nav.dock .admin-tools + hr")
      expect(page).to have_link("Pending Ledger", href: pending_ledger_admin_index_path)
    end

    it "shows no divider without pins" do
      visit root_path
      expect(page).to have_css("nav.dock a.admin-tools")
      expect(page).to have_no_css("nav.dock a.admin-tools ~ hr")
    end

    it "hides them with the flag off" do
      pin_on_admin_homepage
      Flipper.disable(Admin::SidebarLayout::FLAG, user)

      visit root_path
      expect(page).to have_css("nav.dock")
      expect(page).to have_no_css("a[data-admin-pin]", visible: :all)
    end

    it "hides them from someone who is no longer an auditor" do
      pin_on_admin_homepage
      user.update!(access_level: :user)

      visit root_path
      expect(page).to have_css("nav.dock")
      expect(page).to have_no_css("a[data-admin-pin]", visible: :all)
    end
  end
end
