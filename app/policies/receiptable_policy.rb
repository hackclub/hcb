# frozen_string_literal: true

class ReceiptablePolicy < ApplicationPolicy
  def upload?
    return false if user.nil?
    return true if staff?(:write)
    return false unless unlocked?

    present_in_events? || authorizable_allows_upload?
  end
  alias_rule :link?, :mark_no_or_lost?, to: :upload?

  def link_modal? = upload? || staff?(:read)

  private

  # Only expenses can be locked: once their report has been submitted.
  def unlocked? = !record.try(:locked?)

  # A transaction's receipts are attached to its ledger item
  # (https://github.com/hackclub/hcb/issues/14106). Members of the item's own
  # organization may upload; beyond them, who may upload is still the HCB
  # code's call: the people on the transaction (the cardholder, say) may upload
  # without being members of the organization, and a code can span more than
  # one event. An item nothing has mapped to yet has no code and falls back to
  # its primary ledger's event.
  def authorizable
    return @authorizable if defined?(@authorizable)

    @authorizable = record.is_a?(::Ledger::Item) ? (record.hcb_code || record) : record
  end

  def present_in_events?
    return false if authorizable.nil? || user.nil?
    return false unless OrganizerPosition.member_access.where(user:).exists?
    return true if record.is_a?(::Ledger::Item) && member?(record.primary_ledger&.event || record.primary_ledger&.card_grant&.event)

    # Ledger::Item deliberately has no generic `event`/`events` method (it can be
    # mapped onto more than one ledger), so look up its event the same way
    # Ledger::ItemPolicy#rename? does instead of assuming a single association.
    events =
      if authorizable.is_a?(::Ledger::Item)
        [authorizable.primary_ledger&.event]
      else
        authorizable.try(:events) || [authorizable.event]
      end

    events.compact.any? { member?(it) }
  end

  # The authorizable's own policy decides, when it has the rule.
  def authorizable_allows_upload?
    policy = policy_for(record: authorizable, allow_nil: true)
    rule = begin
      policy&.resolve_rule(:receiptable_upload?)
    rescue ActionPolicy::UnknownRule
      nil
    end

    rule.present? && policy.apply(rule)
  end

end
