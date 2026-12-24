# frozen_string_literal: true

class OrganizerPositionInvitePolicy < ApplicationPolicy
  def index?
    return true if staff?(:read)
    return false unless record.event&.users&.include?(user)

    !record.event.two_factor_authentication_overdue_for?(user)
  end

  def create? = admin_or_manager?
  def show? = staff?(:read) || record.user == user
  def accept? = record.user == user
  def reject? = record.user == user
  def cancel? = admin_or_manager?
  def destroy? = cancel?
  def resend? = admin_or_manager?
  def change_position_role? = admin_or_manager? && !record.signee?
  def send_contract? = staff?(:write)

  # A pending invite on the team page: the invitee's email and the resend
  # and cancel buttons.
  alias_rule :view_email?, :view_actions?, to: :auditor_or_reader?
  # Its contract controls: void, resend and sign as HCB.
  alias_rule :manage_contract?, to: :admin?

  # Attributes an invite form may set. Asked about the OrganizerPositionInvite class.
  def permitted_attributes
    attrs = [:email, :role, :enable_controls, :initial_control_allowance_amount]
    attrs.push(:cosigner_email, :include_videos, :is_signee) if staff?(:write)

    attrs
  end

end
