# frozen_string_literal: true

class OrganizerPositionInvitePolicy < ApplicationPolicy
  def index? = staff?(:read) || record.event&.users&.include?(user) || false
  # Inviting an owner sends them a fiscal sponsorship contract, so only admins can
  def create? = record.owner? ? staff?(:write) : admin_or_manager?
  def show? = staff?(:read) || record.user == user
  def accept? = record.user == user
  def reject? = record.user == user
  def cancel? = admin_or_manager?
  def destroy? = cancel?
  def resend? = admin_or_manager?
  # Owner invites are tied to a fiscal sponsorship contract, so only admins
  # can change them (which voids the contract)
  def change_position_role? = record.owner? ? staff?(:write) : admin_or_manager?
  def send_contract? = staff?(:write)

  # A pending invite on the team page: the invitee's email and the resend
  # and cancel buttons.
  alias_rule :view_email?, :view_actions?, to: :auditor_or_reader?
  # Its contract controls: void, resend and sign as HCB.
  alias_rule :manage_contract?, to: :admin?

  # Attributes an invite form may set. Asked about the OrganizerPositionInvite class.
  def permitted_attributes
    attrs = [:email, :role, :enable_controls, :initial_control_allowance_amount]
    attrs.push(:cosigner_email, :include_videos) if staff?(:write)

    attrs
  end

end
