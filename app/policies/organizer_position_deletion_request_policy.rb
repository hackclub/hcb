# frozen_string_literal: true

class OrganizerPositionDeletionRequestPolicy < ApplicationPolicy
  def index? = staff?(:read)

  def create?
    return false unless reader?

    target_is_in_event = record.event.organizer_positions.include?(record.organizer_position)
    target_has_no_open_request = record.organizer_position.organizer_position_deletion_requests.not_closed.none?
    staff?(:write) || (target_is_in_event && target_has_no_open_request && (manager? || record.organizer_position.user == user))
  end

  def show? = staff?(:read)
  # The staff page for a request, and the team page's link to it.
  def review? = staff?(:read)
  def close? = staff?(:write)
  def open? = staff?(:write)
  def assign? = staff?(:write)
  def unassign? = staff?(:write)

end
