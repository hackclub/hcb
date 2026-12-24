# frozen_string_literal: true

class OrganizerPositionPolicy < ApplicationPolicy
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

  # A team member's card or row: their email and the actions block.
  alias_rule :view_email?, :view_actions?, to: :auditor_or_reader?
  # A person's own information, so its own rule.
  def view_phone? = staff?(:read)
  # A person's own information, so its own rule.
  def view_last_active? = staff?(:read)
  # Their contract controls: the signed contract, or send, void and resend.
  alias_rule :manage_contract?, to: :admin?

  private

  def admin_or_contract_signee?
    return true if staff?(:write)
    return false if user.nil? || record.event.two_factor_authentication_overdue_for?(user)

    ::OrganizerPosition.find_by(user:, event: record.event)&.is_signee || false
  end

end
