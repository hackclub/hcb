# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin tools pinned cards", type: :system do
  let(:user) { create(:user, :make_auditor) }

  let(:pinned_section) { find("[data-admin-tools-pinned-cards-target=pinnedSection]", visible: :all) }
  let(:pinned_grid) { "[data-admin-tools-pinned-cards-target=pinnedGrid]" }

  before do
    # Admin layout pages throw "Identifier 'BK' has already been declared" under Cuprite. Re-calling
    # `driven_by :cuprite` keeps the session the shared hook already opened, so use a driver of our own.
    Capybara.register_driver(:cuprite_admin_pinned_cards) do |app|
      Capybara::Cuprite::Driver.new(
        app,
        window_size: [1400, 900],
        timeout: 15,
        process_timeout: 60,
        js_errors: false,
        url_whitelist: [/\Ahttp:\/\/127\.0\.0\.1:\d+\//],
      )
    end
    Capybara.current_driver = :cuprite_admin_pinned_cards
    allow_any_instance_of(ApplicationController).to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.day.from_now, verified: true))
    # The async badges would otherwise call Airtable and other external services
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  def pin_icon(card_id)
    find("##{card_id} [data-admin-tools-pinned-cards-target=pin]", visible: :all)
  end

  def pinned_card_ids
    all("#{pinned_grid} > div", visible: :all).map { |card| card[:id] }
  end

  it "pins cards on the admin tools page and shows them on the admin homepage" do
    visit admin_index_path
    expect(pinned_section).not_to be_visible

    visit admin_tools_path
    pin_icon("card-ledger").click
    pin_icon("card-users").click

    expect(page).to have_current_path(admin_tools_path) # the click didn't follow the card's link
    expect(pin_icon("card-ledger")[:color]).to eq("orange")
    expect(page).to have_css("#task-grid > #card-ledger") # pinning leaves the card where it is

    pin_icon("card-users").click
    expect(pin_icon("card-users")[:color]).to eq("var(--muted)")
    pin_icon("card-users").click

    visit admin_index_path
    expect(pinned_section).to be_visible
    expect(page).to have_css("#{pinned_grid} #card-ledger")
    expect(pinned_card_ids).to eq(%w[card-ledger card-users])
    expect(pin_icon("card-ledger")[:color]).to eq("orange")

    # Unpinning from the homepage takes the card off it
    pin_icon("card-users").click
    expect(pinned_card_ids).to eq(%w[card-ledger])
    expect(page).to have_current_path(admin_index_path)

    pin_icon("card-ledger").click
    expect(page).to have_css("[data-admin-tools-pinned-cards-target=pinnedSection]", visible: :hidden)

    refresh
    expect(pinned_section).not_to be_visible
  end

  it "shows pins saved by the old Alpine implementation" do
    visit admin_index_path
    # Alpine's $persist stored pins under this key, JSON-encoded. Admins with
    # existing pins should keep them after the switch to Stimulus.
    page.execute_script(<<~JS)
      localStorage.setItem("_x_pinned_cards", JSON.stringify([
        { id: "card-flipper", old_grid_id: "other-grid" },
        { id: "card-pvsa", old_grid_id: "old-card-grid" },
        { id: "card-removed-since", old_grid_id: "other-grid" },
      ]))
    JS
    refresh

    expect(pinned_section).to be_visible
    expect(page).to have_css("#{pinned_grid} #card-pvsa")
    expect(pinned_card_ids).to eq(%w[card-flipper card-pvsa])

    visit admin_tools_path
    expect(pin_icon("card-pvsa")[:color]).to eq("orange")
    find("summary", text: "Old cards").click # PVSA is in the collapsed section
    pin_icon("card-pvsa").click

    visit admin_index_path
    expect(page).to have_css("#{pinned_grid} #card-flipper")
    expect(pinned_card_ids).to eq(%w[card-flipper])
  end
end
