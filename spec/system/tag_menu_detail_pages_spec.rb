# frozen_string_literal: true

require "rails_helper"

# The "+ Add tag" menu rendered whole, on pages with one transaction (unlike a
# ledger row's, which loads on open: see ledger_tag_menu_spec)
RSpec.describe "The add-tag menu on a transaction's own page", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, :with_positive_balance) }
  let(:item) { event.canonical_transactions.sole.local_hcb_code.ledger_item }
  let!(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }
  let(:menu) { ".menu__content" }

  before do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
    sign_in(user)
  end

  def dismiss_welcome
    click_on "No thanks, bring me straight to HCB" if page.has_button?("No thanks, bring me straight to HCB", wait: 1)
  end

  it "toggles a tag from the HCB code page, with a styled Create tag link" do
    visit hcb_code_path(item.hcb_code)
    dismiss_welcome

    click_on "+ Add tag"
    within(menu) do
      expect(page).to have_button("Snacks")
      link = find("a", text: "Create tag")
      expect(link.evaluate_script("getComputedStyle(this).display")).to eq("flex")
      click_on "Snacks"
    end

    expect(page).to have_css(".ledger_item_#{item.hashid}_tags", text: "Snacks")
    expect(item.reload.tags).to include(tag)
  end
end
