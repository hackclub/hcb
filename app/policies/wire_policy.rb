# frozen_string_literal: true

class WirePolicy < ApplicationPolicy
  def new?
    auditor_or_user?
  end

  def show?
    user&.auditor?
  end

  def show_in_v4?
    auditor_or_user?
  end

  # Anyone holding the signed tracking link can also view it (see `WiresController#track`).
  def track?
    return false if user.nil?

    user.auditor? || record.reimbursement_payout_holding&.report&.user == user
  end

  def create?
    user_who_can_transfer?
  end

  def send_wire?
    user&.admin?
  end

  def reject?
    user_who_can_transfer?
  end

  def edit?
    user&.admin? && record.pending?
  end

  def update?
    user&.admin? && record.pending?
  end

  private

  def auditor_or_user?
    user&.auditor? || OrganizerPosition.role_at_least?(user, record.event, :reader)
  end

  def user_who_can_transfer?
    EventPolicy.new(user, record.event).create_transfer?
  end

end
