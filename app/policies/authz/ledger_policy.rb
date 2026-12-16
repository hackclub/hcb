# frozen_string_literal: true

class Authz::LedgerPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || reader?

  private

  def membership_event = record.event || record.card_grant&.event

end
