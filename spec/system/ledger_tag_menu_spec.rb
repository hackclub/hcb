# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A ledger row's add-tag menu", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, :with_positive_balance) }
  let(:item) { event.canonical_transactions.sole.local_hcb_code.ledger_item }
  let!(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }

  before do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
    sign_in(user)
  end

  [["new ledger", :event_ledger_path], ["transactions page", :event_transactions_path]].each do |page_name, path|
    it "loads the org's tags when opened on the #{page_name}, and toggles one" do
      visit public_send(path, event)
      click_on "No thanks, bring me straight to HCB"
      expect(page).to have_no_css(".welcome")

      # Nothing about the tags is in the page until the menu opens
      expect(page).to have_no_css("form[action='#{ledger_item_toggle_tag_path(item)}']", visible: :all)

      find("tr.transaction", text: "TEST DONATION").hover
      click_on "+ Add tag"
      within(".menu__content") do
        expect(page).to have_button("Snacks")
        expect(page).to have_link("Create tag")
        click_on "Snacks"
      end

      expect(page).to have_css(".ledger_item_#{item.hashid}_tags", text: "Snacks")
      expect(item.reload.tags).to include(tag)
    end
  end
end
