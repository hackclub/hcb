# frozen_string_literal: true

class OrganizerPositionInvitePolicy < ApplicationPolicy
  def index? = staff?(:read) || record.event&.users&.include?(user) || false
  def create? = admin_or_manager?
  def show? = staff?(:read) || record.user == user
  def accept? = record.user == user
  def reject? = record.user == user
  def cancel? = admin_or_manager?
  def destroy? = cancel?
  def resend? = admin_or_manager?
  def change_position_role? = admin_or_manager? && !record.signee?
  def send_contract? = staff?(:write)

  # Attributes an invite form may set. Asked about the OrganizerPositionInvite class.
  def permitted_attributes
    attrs = [:email, :role, :enable_controls, :initial_control_allowance_amount]
    attrs.push(:cosigner_email, :include_videos, :is_signee) if staff?(:write)

    attrs
  end

  private

  def admin_or_manager? = staff?(:write) || manager?

end
