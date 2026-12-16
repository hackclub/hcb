# frozen_string_literal: true

class Authz::OrganizerPositionInvite::RequestPolicy < Authz::ApplicationPolicy
  def create? = record.requester == user && record.link.active?
  def approve? = admin_or_manager?
  def deny? = admin_or_manager? || record.requester == user

  private

  def admin_or_manager? = staff?(:write) || manager?
  def membership_event = record.link.event

end
