# frozen_string_literal: true

class WirePolicy < ApplicationPolicy
  def new? = staff?(:read) || reader?
  def show? = staff?(:read)

  def show_in_v4?
    auditor_or_user?
  end

  # Anyone holding the signed tracking link can also view it (see `WiresController#track`).
  def track?
    return false if user.nil?

    staff?(:read) || record.reimbursement_payout_holding&.report&.user == user
  end

  def create? = can_transfer?
  def send_wire? = staff?(:write)
  def reject? = can_transfer?
  def update? = staff?(:write) && record.pending?

  private

  # Without an org (it was deleted) nobody can. Pundit refused here too.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
