# frozen_string_literal: true

# Builders for specs of receipt matching: a user's card charge missing a receipt, a receipt in their bin, and
# the shadow run that read it.
module ReceiptMatchSupport
  MatchResult = Data.define(:ledger_item_id)

  # A card charge on the user's card, missing its receipt: its ledger item. It builds a whole card (an event, a
  # cardholder, a Stripe authorization): about half a second. Use `create(:ledger_item)` when only the item matters.
  def create_card_charge(user:, amount_cents: -12_34)
    event = create(:event)
    stripe_card = create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:), event:)
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card:, amount_cents:)
    canonical_pending_transaction = create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents:, event:)
    canonical_pending_transaction.local_hcb_code.reload.ledger_item
  end

  def create_bin_receipt(user:, suggested_memo: nil)
    receipt = Receipt.new(user:, upload_method: :receipt_center)
    receipt.file.attach(io: File.open(file_fixture("receipt.png")), filename: "receipt.png", content_type: "image/png")
    receipt.save!
    receipt.update!(suggested_memo:, data_extracted: true) if suggested_memo
    receipt
  end

  # A finished shadow run in which the model picked `llm` (a ledger item, or nil for none) and the Ruby matcher `ruby`.
  # Returns its properties.
  def create_match_run(receipt:, llm:, ruby: llm, offered: [ruby, llm].compact.uniq)
    call_id = ReceiptService::MatchLog.call_id_for(receipt)
    ReceiptService::MatchLog.record_run!(ruby: MatchResult.new(ruby&.public_id), llm: MatchResult.new(llm&.public_id),
                                         match: ruby&.id == llm&.id, error: nil, offered_ids: offered.map(&:public_id),
                                         metadata: { call_id:, request_id: "#{call_id}.1", model: "test" }).properties
  end

  # The shadow runs recorded so far, as Ahoy events.
  def match_runs
    Ahoy::Event.where(name: ReceiptService::MatchLog::RUN)
  end

  # The events recorded about people's reactions (not the shadow runs), as Ahoy events.
  def match_events
    Ahoy::Event.where(name: ReceiptService::MatchLog::NAMES.values)
  end

end

RSpec.configure { |config| config.include ReceiptMatchSupport }
