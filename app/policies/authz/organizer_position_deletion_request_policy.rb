# frozen_string_literal: true

class Authz::OrganizerPositionDeletionRequestPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)

  def create?
    return false unless reader?

    target_is_in_event = record.event.organizer_positions.include?(record.organizer_position)
    target_has_no_pending_request = record.organizer_position.organizer_position_deletion_requests.under_review.none?
    staff?(:write) || (target_is_in_event && target_has_no_pending_request && manager?) || record.organizer_position.user == user
  end

  def show? = staff?(:read)
  def close? = staff?(:write)
  def open? = staff?(:write)
  def assign? = staff?(:write)
  def unassign? = staff?(:write)

end
