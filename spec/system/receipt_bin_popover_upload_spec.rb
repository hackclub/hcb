# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Adding a receipt to a transaction opened over the Receipt Bin", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event) }
  let_it_be(:card) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:)) }
  let(:charge) do
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card: card, amount_cents: -1234, stripe_merchant_category_code: "5462")
    create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents: -1234, event:)
  end
  let(:item) { charge.local_hcb_code.ledger_item }
  let(:popover) { "#shared_popover" }

  # A 1x1 PNG
  let(:png_base64) { "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" }

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:)
  end

  before do
    sign_in(user)
    charge
    visit my_inbox_path
    find("[data-popover-frame-id='#{item.public_id}']", match: :first).execute_script("this.click()")
    expect(page).to have_css("#{popover} turbo-frame##{item.public_id}[complete]", wait: 20)
  end

  it "opens the transaction's file input, not the Receipt Bin's" do
    in_popover = evaluate_script(<<~JS)
      (() => {
        const dialog = document.querySelector('#shared_popover')
        return dialog.contains(dialog.querySelector('#upload-receipt-button').control)
      })()
    JS
    expect(in_popover).to be(true)
  end

  it "attaches a pasted file to the transaction" do
    execute_script(<<~JS, png_base64)
      const bytes = Uint8Array.from(atob(arguments[0]), c => c.charCodeAt(0))
      const data = new DataTransfer()
      data.items.add(new File([bytes], 'image.png', { type: 'image/png' }))
      document.body.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    JS

    expect(page).to have_css("#{popover} .receipt:not(.receipt--uploading)", wait: 20)
    expect(page).to have_css("#shared_popover_flash [data-behavior='flash']", text: "Receipt added!")
    expect(item.receipts.count).to eq(1)
    expect(Receipt.where(receiptable: nil).count).to eq(0)
  end
end
