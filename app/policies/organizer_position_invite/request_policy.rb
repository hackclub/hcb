# frozen_string_literal: true

class OrganizerPositionInvite::RequestPolicy < ApplicationPolicy
  # Callers check that the link is still active.
  def create? = record.requester == user
  def approve? = admin_or_manager?
  def deny? = admin_or_manager? || record.requester == user

  private

  def membership_event = record.link.event

end
