# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Pinning admin pages to the admin homepage", type: :system do
  let(:user) { create(:user, :make_auditor) }

  let(:pinned_section) { find("main section[data-admin-pins-target=pinnedSection]", visible: :all) }
  let(:pinned_grid) { "turbo-frame#admin_pinned_cards .admin-pinned-grid" }

  before do
    # Admin layout pages throw "Identifier 'BK' has already been declared" under Cuprite. Re-calling
    # `driven_by :cuprite` keeps the session the shared hook already opened, so use a driver of our own.
    Capybara.register_driver(:cuprite_admin_pins) do |app|
      Capybara::Cuprite::Driver.new(
        app,
        window_size: [1400, 900],
        timeout: 15,
        process_timeout: 60,
        js_errors: false,
        url_whitelist: [/\Ahttp:\/\/127\.0\.0\.1:\d+\//],
      )
    end
    Capybara.current_driver = :cuprite_admin_pins
    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    allow_any_instance_of(ApplicationController).to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.day.from_now, verified: true))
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
    expect(sidebar_pin("card-pending-ledger")[:color]).to eq("orange")
    expect(page).to have_css("#{pinned_grid} #pinned-card-pending-ledger")

    sidebar_pin("card-feature-flags").click
    open_sidebar_section("Old tools")
    sidebar_pin("card-pvsa").click # a tool outside the sidebar's nav
    expect(page).to have_css("#{pinned_grid} #pinned-card-pvsa")
    expect(pinned_card_ids).to eq(%w[card-pending-ledger card-feature-flags card-pvsa])

    # Unpinning from the homepage updates the sidebar too
    unpin_tile("card-pending-ledger")
    expect(page).to have_no_css("#{pinned_grid} #pinned-card-pending-ledger")
    expect(sidebar_pin("card-pending-ledger")[:color]).to eq("var(--muted)")

    # Pins are kept across pages, and the sidebar shows them anywhere
    visit events_admin_index_path
    expect(sidebar_pin("card-feature-flags")[:color]).to eq("orange")
    sidebar_pin("card-feature-flags").click

    visit admin_index_path
    expect(page).to have_css("#{pinned_grid} #pinned-card-pvsa")
    expect(pinned_card_ids).to eq(%w[card-pvsa])

    unpin_tile("card-pvsa")
    expect(page).to have_css("main section[data-admin-pins-target=pinnedSection]", visible: :hidden)
  end

  it "keeps pins made on the old admin tools cards, including renamed ones" do
    visit admin_index_path
    # Alpine's $persist stored pins under this key, JSON-encoded.
    page.execute_script(<<~JS)
      localStorage.setItem("_x_pinned_cards", JSON.stringify([
        { id: "card-flipper", old_grid_id: "other-grid" },
        { id: "card-ledger", old_grid_id: "task-grid" },
        { id: "card-removed-since", old_grid_id: "other-grid" },
      ]))
    JS
    refresh

    expect(page).to have_css("#{pinned_grid} #pinned-card-ledger")
    expect(pinned_card_ids).to eq(%w[card-feature-flags card-ledger])
    expect(sidebar_pin("card-feature-flags")[:color]).to eq("orange")
  end

  it "no longer shows admin tools on the user home page" do
    visit root_path
    expect(page).to have_no_css("[data-admin-pins-target]", visible: :all)
    expect(page).to have_no_css("turbo-frame#admin_tools", visible: :all)
  end
end
