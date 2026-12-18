# frozen_string_literal: true

class Ledger::ItemPolicy < ApplicationPolicy
  def show?
    # An item on no ledger is for admins only.
    return staff?(:write) unless record.primary_ledger

    allowed_to?(:show?, record.primary_ledger) || cardholder?
  end
  alias_rule :hcb?, to: :show?

  # A card grant's ledger has no org of its own, so its deposits are for the
  # grant's org.
  def view_verification_deposits? = staff?(:read) || reader?(owning_event)
  alias_rule :view_admin_only_comments?, to: :auditor?

  def pin? = member?
  alias_rule :unpin?, :rename?, :invoice_as_personal_transaction?, :dispute?, to: :pin?

  # The remove button on an item's tags. Admins get it on an item with no
  # org too.
  def remove_tag? = staff?(:write) || toggle_tag?

  # Members link money in on their own ledger. A manager of another
  # organization can link a transfer it sent, from here or from their own
  # side. Repayment.match_candidates decides which transactions each sees.
  def mark_repayment?
    member? || (user.present? && user.manageable_events.exists? &&
      allowed_to?(:repay?, ::Disbursement.new(destination_event: record.primary_ledger&.event)))
  end

  # A ledger item has one primary ledger (an org's or a card grant's), so a
  # tag applies within that one org. Asked as a rule, there's no tag; callers
  # that have one call toggle_tag?(tag) on the policy.
  def toggle_tag?(tag = nil)
    return false if owning_event.nil?
    return false unless member?(owning_event)

    tag.nil? || owning_event == tag.event
  end

  private

  def membership_event = record.primary_ledger&.event

  # Admins hold every role, even on a card grant's ledger, which has no org.
  def member?(...) = staff?(:write) || super

  # The org whose ledger the item is on, a card grant's org for its ledger.
  def owning_event = record.primary_ledger&.event || record.primary_ledger&.card_grant&.event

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
