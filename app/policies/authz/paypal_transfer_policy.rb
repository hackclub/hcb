# frozen_string_literal: true

class Authz::PaypalTransferPolicy < Authz::ApplicationPolicy
  def approve? = staff?(:write)
  def reject? = can_transfer?
  def mark_failed? = staff?(:write)

  private

  # Without an org (it was deleted) nobody can. Pundit refused here too.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
