# frozen_string_literal: true

class Ledger::ItemPolicy < ApplicationPolicy
  def show?
    # An item on no ledger is for admins only.
    return staff?(:write) unless record.primary_ledger

    allowed_to?(:show?, record.primary_ledger) || cardholder?
  end
  alias_rule :hcb?, to: :show?

  def pin? = member?
  alias_rule :unpin?, :rename?, :invoice_as_personal_transaction?, :dispute?, to: :pin?

  # Members link money in on their own ledger. A manager of another
  # organization can link a transfer it sent, from here or from their own
  # side. Repayment.match_candidates decides which transactions each sees.
  def mark_repayment?
    member? || (user.present? && user.manageable_events.exists? &&
      allowed_to?(:repay?, ::Disbursement.new(destination_event: record.primary_ledger&.event)))
  end

  # Who may attach receipts to this item, through ReceiptablePolicy. A
  # transaction's receipts are attached to its ledger item
  # (https://github.com/hackclub/hcb/issues/14106), but who may upload them is
  # still the HCB code's call: the people on the transaction (the cardholder,
  # say) may upload without being members of the organization, and a code can
  # span more than one event. An item nothing has mapped to yet has no code and
  # falls back to its primary ledger's event.
  def receiptable_upload?
    return allowed_to?(:receiptable_upload?, record.hcb_code) if record.hcb_code

    member?(tag_event)
  end

  # Who may delete a receipt attached to this item, through ReceiptPolicy.
  def receipt_destroy? = tag_event.present? && member?(tag_event)

  # A ledger item has one primary ledger (an org's or a card grant's), so a
  # tag applies within that one org. Callers pass the tag to the facade.
  def toggle_tag?(tag = nil)
    return false if tag_event.nil?
    return false unless member?(tag_event)

    tag.nil? || tag_event == tag.event
  end

  private

  def membership_event = record.primary_ledger&.event

  # Admins hold every role, even on a card grant's ledger, which has no org.
  def member?(...) = staff?(:write) || super

  def tag_event = record.primary_ledger&.event || record.primary_ledger&.card_grant&.event

  # A cardholder needn't hold a position in the card's org (a grantee, or
  # someone whose card outlived their membership), but the charges on their
  # own card are theirs to see, as HcbCodePolicy#show? lets them: they upload
  # the receipt. The rest of the ledger stays the org's.
  #
  # The first clause keeps a signed-out request from matching a charge whose
  # cardholder can't be resolved.
  def cardholder?
    user.present? && record.linked_object_type == "CardCharge" && record.linked_object&.stripe_cardholder&.user == user
  end

end
