# frozen_string_literal: true

# Receipt actions on any Receiptable. Who may attach receipts to a record is up
# to that record's own policy, through its `receiptable_upload?`.
class ReceiptablePolicy < ApplicationPolicy
  def upload? = record_allows_upload?
  alias_rule :link?, :mark_no_or_lost?, to: :upload?

  def link_modal? = upload? || staff?(:read)

  private

  # The record's own policy decides, when it has the rule.
  def record_allows_upload?
    policy = policy_for(record:, allow_nil: true)
    rule = begin
      policy&.resolve_rule(:receiptable_upload?)
    rescue ActionPolicy::UnknownRule
      nil
    end

    rule.present? && policy.apply(rule)
  end

end
