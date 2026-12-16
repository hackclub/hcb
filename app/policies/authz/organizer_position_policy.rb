# frozen_string_literal: true

class Authz::OrganizerPositionPolicy < Authz::ApplicationPolicy
  def destroy? = admin_or_contract_signee?
  def set_index? = record.user == user
  def mark_visited? = record.user == user

  def change_position_role?
    return false unless user
    return false if record.user == user && !admin_or_manager?
    return false if record.signee?

    admin_or_manager?
  end

  def can_request_removal? = admin_or_manager? || record.user == user
  def view_allowances? = admin_or_manager? || record.user == user || staff?(:read)

  private

  # The manager role on the position's org, not on the position.
  def admin_or_manager? = staff?(:write) || manager?

  def admin_or_contract_signee? = staff?(:write) || ::OrganizerPosition.find_by(user:, event: record.event)&.is_signee || false

end
