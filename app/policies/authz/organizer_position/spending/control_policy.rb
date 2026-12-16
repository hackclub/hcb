# frozen_string_literal: true

class Authz::OrganizerPosition::Spending::ControlPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read) || manager? || own_control?

  # Don't have to make sure you're not setting the control on yourself as
  # if you're here it means you're a manager, but you can't set controls
  # against managers; so it's okay.
  def create? = staff?(:write) || (manager? && !record.organizer_position.manager?)

  def destroy? = staff?(:write) || manager?

  private

  def own_control? = user.present? && user == record.organizer_position.user
  def membership_event = record.organizer_position.event

end
