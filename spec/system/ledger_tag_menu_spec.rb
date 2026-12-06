# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A ledger row's add-tag menu", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, :with_positive_balance) }
  let(:item) { event.canonical_transactions.sole.local_hcb_code.ledger_item }
  let!(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }
  let(:row) { find("tr.transaction", text: "TEST DONATION") }
  let(:menu) { ".menu__content" }

  before do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
    sign_in(user)
  end

  def visit_ledger(path = :event_ledger_path)
    visit public_send(path, event)
    click_on "No thanks, bring me straight to HCB"
    expect(page).to have_no_css(".welcome")
  end

  def open_menu
    row.hover
    click_on "+ Add tag"
    expect(page).to have_css(menu, visible: true)
  end

  [["new ledger", :event_ledger_path], ["transactions page", :event_transactions_path]].each do |page_name, path|
    context "on the #{page_name}" do
      before { visit_ledger(path) }

      it "loads the org's tags when opened, and toggles one on and off" do
        # Nothing about the tags is in the page until the menu opens
        expect(page).to have_no_css("form[action='#{ledger_item_toggle_tag_path(item)}']", visible: :all)

        open_menu
        within(menu) do
          expect(page).to have_button("Snacks")
          expect(page).to have_link("Create tag")
          click_on "Snacks"
        end

        expect(page).to have_css(".ledger_item_#{item.hashid}_tags", text: "Snacks")
        expect(item.reload.tags).to include(tag)
        # Still open, with the tag checked
        within(menu) { expect(page).to have_button("Snacks ✓") }

        within(menu) { click_on "Snacks ✓" }
        expect(page).to have_no_css(".ledger_item_#{item.hashid}_tags", text: "Snacks")
        expect(item.reload.tags).not_to include(tag)
      end

      it "shows the item's current tags each time it opens" do
        open_menu
        within(menu) do
          expect(page).to have_button("Snacks")
          expect(page).to have_no_text("✓")
        end
        find("body").send_keys(:escape)
        expect(page).to have_no_css(menu)

        item.tags << tag

        open_menu
        within(menu) { expect(page).to have_button("Snacks ✓") }
      end

      it "creates a tag from its Create tag link, applied to the item" do
        open_menu
        within(menu) { click_on "Create tag" }

        within("#create_tag") do
          # Typed, the emoji arrives a UTF-16 half at a time, which emoji-picker rejects
          execute_script("document.querySelector('#create_tag input[name=emoji]').value = '🚀'")
          fill_in placeholder: "Tag name", with: "Launch"
          click_on "Create"
        end

        expect(page).to have_css(".ledger_item_#{item.hashid}_tags", text: "Launch")
        expect(item.reload.tags.map(&:label)).to include("Launch")
      end

      it "deletes a tag after confirming" do
        open_menu
        within(menu) { find("button[title='Delete this tag']").click }
        click_on "Confirm"

        expect(page).to have_no_css(".swal-overlay--show-modal")
        expect { tag.reload }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  it "styles the Create tag link like the menu's other actions" do
    visit_ledger
    open_menu

    link = find("#{menu} a", text: "Create tag")
    expect(link.evaluate_script("getComputedStyle(this).display")).to eq("flex")
    expect(link.evaluate_script("getComputedStyle(this).paddingTop")).to eq("4px") # menu__content--compact
  end

  it "says so when the tags can't load, instead of spinning forever" do
    visit_ledger
    # As when they've lost access since the page loaded
    allow_any_instance_of(Ledger::ItemPolicy).to receive(:toggle_tag?).and_return(false)

    open_menu

    within(menu) do
      expect(page).to have_css("[role='alert']", text: "Couldn't load tags. Try reloading the page.")
      expect(page).to have_no_css("img[alt='Loading tags']")
      expect(page).to have_no_text("Content missing")
    end
  end

  it "stays usable when closed while its tags are still loading" do
    visit_ledger
    allow_any_instance_of(Ledger::ItemsController).to receive(:tag_menu).and_wrap_original do |original, *args|
      sleep 0.5
      original.call(*args)
    end

    row.hover
    click_on "+ Add tag"
    find("body").send_keys(:escape)
    expect(page).to have_no_css(menu)

    open_menu
    within(menu) { expect(page).to have_button("Snacks") }
  end
end
