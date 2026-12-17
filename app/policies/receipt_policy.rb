# frozen_string_literal: true

class ReceiptPolicy < ApplicationPolicy
  def destroy?
    return false if record.nil?
    return true if staff?(:write)

    # the receipt is in receipt bin.
    if record.receiptable.nil?
      return record.user == user
    end

    # who may delete a receipt attached to a record is up to that record's own policy.
    receiptable_allows?(:receipt_destroy?) && unlocked?
  end

  def link? = record.receiptable.nil? && record.user == user
  def reverse? = record.user == user && unlocked?

  private

  # The receiptable's own policy decides, when it has the rule.
  def receiptable_allows?(rule_name)
    policy = policy_for(record: record.receiptable, allow_nil: true)
    rule = begin
      policy&.resolve_rule(rule_name)
    rescue ActionPolicy::UnknownRule
      nil
    end

    rule.present? && policy.apply(rule)
  end

  def unlocked? = !record&.receiptable.try(:locked)

end
