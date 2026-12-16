# frozen_string_literal: true

class Authz::IncreaseCheckPolicy < Authz::ApplicationPolicy
  def new? = staff?(:read) || reader?
  def create? = can_transfer?
  def approve? = staff?(:write)
  def stop? = can_transfer? && record.can_stop?
  def reject? = can_transfer?

  private

  def can_transfer? = allowed_to?(:create_transfer?, record.event)

end
