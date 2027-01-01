# frozen_string_literal: true

class LedgerPolicy < ApplicationPolicy
  def show? = staff?(:read) || reader?
  # The ledger's own page, with every item on it.
  def view_details? = staff?(:read) || reader?
  # Filtering the ledger with a raw JSON query.
  alias_rule :run_raw_query?, to: :auditor?

  private

  def membership_event = record.event || record.card_grant&.event

end
