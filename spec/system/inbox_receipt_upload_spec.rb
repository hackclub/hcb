# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Uploading a receipt from a row on My receipts", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event) }
  let(:card) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:)) }
  let(:charge) do
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card: card, amount_cents: -1234, stripe_merchant_category_code: "5462")
    create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents: -1234, event:)
  end
  let(:item) { charge.local_hcb_code.ledger_item }

  # A 1x1 PNG
  let(:png_base64) { "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" }

  before do
    create(:organizer_position_invite, :accepted, event:, user:)
    sign_in(user)
    charge
    visit my_inbox_path
  end

  it "refreshes the page with a flash" do
    execute_script(<<~JS, ActionView::RecordIdentifier.dom_id(item, :receipt_file), png_base64)
      const bytes = Uint8Array.from(atob(arguments[1]), c => c.charCodeAt(0))
      const data = new DataTransfer()
      data.items.add(new File([bytes], 'receipt.png', { type: 'image/png' }))
      const input = document.getElementById(arguments[0])
      input.files = data.files
      input.dispatchEvent(new Event('change', { bubbles: true }))
    JS

    expect(page).to have_css("[data-behavior='flash']", text: "Receipt added!", wait: 20)
    expect(page).to have_no_css("##{ActionView::RecordIdentifier.dom_id(item, :receipt_action)}")
  end
end
