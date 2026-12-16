# frozen_string_literal: true

class Authz::WirePolicy < Authz::ApplicationPolicy
  def new? = staff?(:read) || reader?
  def show? = staff?(:read)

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

  def can_transfer? = allowed_to?(:create_transfer?, record.event)

end
