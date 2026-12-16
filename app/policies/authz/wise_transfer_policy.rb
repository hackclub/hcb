# frozen_string_literal: true

class Authz::WiseTransferPolicy < Authz::ApplicationPolicy
  def new? = staff?(:read) || reader?
  def create? = can_transfer?
  def show? = staff?(:read)
  def approve? = staff?(:write)
  def reject? = staff?(:write)
  def update? = staff?(:write)
  def mark_sent? = staff?(:write)
  def mark_failed? = staff?(:write)

  # Signed out, Pundit raised on `user.events`.
  def generate_quote? = staff?(:read) || (user.present? && user.events.any?)

  private

  # Without an org (it was deleted) nobody can. Pundit refused here too.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
