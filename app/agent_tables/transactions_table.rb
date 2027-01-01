# frozen_string_literal: true

class TransactionsTable < ApplicationTable
  description <<~TEXT
    Money moving in or out of an organization, one row per line on its ledger: a card charge,
    a donation, a transfer, a fee. Pending and settled activity for the same thing is one row.
    Negative amounts leave the organization.
  TEXT

  source { Ledger::Item.includes(:hcb_code, :tags, primary_ledger: [:event, :card_grant]) }
  stale_after 5.minutes

  team_rows(:reader) { |item, context| context[:organization_ids][item.id] }
  # A cardholder sees the charges on their own card, in the organization or not.
  own_rows(as: :reader) { |item, context| context[:cardholder_user_ids][item.id] }

  # Moving a transaction to another organization rewrites its mapping. The
  # organizations and card grants on both ends are redone because the row's
  # organization_id and card_grant_id change (see AgentDb::Refresher).
  refresh_when "Ledger::Mapping", via: :ledger_item_id
  refresh_when "Ledger::Item::Tag", via: :ledger_item_id
  refresh_when("Tag") { |tags| Ledger::Item::Tag.where(tag_id: tags.select(:id)).pluck(:ledger_item_id) }

  refresh_ignores "HcbCode", "Only its ID is read, for the row's link."
  refresh_ignores "Ledger", "Only read to find the organization or card grant. Which ledger a transaction is on is followed through Ledger::Mapping."
  refresh_ignores "Event", "Only its ID is read."
  refresh_ignores "CardGrant", "Only its ID is read."
  refresh_ignores "CardCharge", "Only read to find the cardholder. A charge doesn't move to another card."
  refresh_ignores "StripeCard", "Only read to find the cardholder. A card doesn't change hands."
  refresh_ignores "StripeCardholder", "Only its user ID is read, which doesn't change."

  TYPES = {
    nil                            => "bank_transaction",
    "Disbursement::Outgoing"       => "internal_transfer_out",
    "Disbursement::Incoming"       => "internal_transfer_in",
    "Reimbursement::ExpensePayout" => "reimbursement",
    "Reimbursement::PayoutHolding" => "reimbursement_holding",
    "IncreaseCheck"                => "check",
  }.freeze

  batch do |items|
    # Everything else a row says about what the transaction is for is kept
    # on the item itself, so card charges are the only linked records read.
    charged = items.select { |item| item.linked_object_type == "CardCharge" }
    charges = CardCharge.where(id: charged.map(&:linked_object_id)).includes(stripe_card: :stripe_cardholder).index_by(&:id)

    {
      organization_ids: items.to_h { |item| [item.id, item.primary_ledger&.event_id || item.primary_ledger&.card_grant&.event_id] },
      cardholder_user_ids: charged.to_h { |item| [item.id, charges[item.linked_object_id]&.stripe_card&.stripe_cardholder&.user_id] },
    }
  end

  id "The transaction's ID, like lit_Xk3p."
  url { |item| item.hcb_code && urls.hcb_code_url(item.hcb_code) }

  column(:organization_id, :text, "The organization whose ledger it's on. NULL for a bank transaction HCB hasn't matched to one yet.", team: :reader, references: :organizations) { |item, context| public_id_of(Event, context[:organization_ids][item.id]) }
  column(:card_grant_id, :text, "Set when it was spent from, or moved into, a card grant.", team: :reader, references: :card_grants) { |item| public_id_of(CardGrant, item.primary_ledger&.card_grant_id) }
  column :amount_cents, :bigint, "In cents. Negative is money out.", team: :reader
  column :memo, :text, "What the ledger shows as its description. People can rename it.", team: :reader, user_written: true
  column(:type, :text, "What kind of movement: card_charge, donation, invoice, ach_transfer, wire, check, check_deposit, internal_transfer_in, internal_transfer_out, reimbursement, bank_fee, bank_transaction and others.", team: :reader) { |item| TYPES.fetch(item.linked_object_type) { item.linked_object_type.underscore.tr("/", "_") } }
  column :status, :text, "intended (planned, no money moved), pending, settled, reversed, released, rejected, failed, canceled or declined.", team: :reader
  column(:affects_balance, :boolean, "Whether it counts in the organization's balance_cents. False for something only planned, like an unpaid invoice.", team: :reader) { |item| item.ct_count.positive? || item.cpt_count.positive? }
  column(:occurred_at, :timestamp, "The time the ledger sorts it by: when it settled, or else when it went pending, or else when it was planned.", team: :reader) { |item| item.datetime }
  column :pending_at, :timestamp, "When it first showed as pending.", team: :reader
  column :settled_at, :timestamp, "When the money actually moved.", team: :reader
  column(:author_user_id, :text, "The person who spent or sent it, when HCB knows.", team: :reader) { |item| public_id_of(User, item.author_id) }
  column(:receipt_required, :boolean, "Whether HCB asks for a receipt.", team: :reader) { |item| !!item.receipt_required? }
  column :receipt_count, :integer, "Receipts attached.", team: :reader
  column(:receipt_waived_at, :timestamp, "When someone marked the receipt as lost or not needed.", team: :reader) { |item| item.marked_no_or_lost_receipt_at }
  column(:tags, :text_array, "The organization's own tags on it.", team: :reader, user_written: true) { |item| item.tags.map(&:label).sort }
  column(:comment_count, :integer, "Comments its organization can see.", team: :reader) { |item| item.not_admin_only_comment_count }
  column :created_at, :timestamp, "When HCB first recorded it.", team: :reader

  column(:staff_comment_count, :integer, "Comments only HCB staff can see.") { |item| item.comment_count - item.not_admin_only_comment_count }

end
