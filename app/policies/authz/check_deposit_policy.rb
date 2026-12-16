# frozen_string_literal: true

class Authz::CheckDepositPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || reader?
  def index? = show? && check_deposits_enabled?
  def create? = member? && !record.event.demo_mode? && check_deposits_enabled?

  # You can view the check deposit images (front & back) as long as you meet
  # at least one of the following conditions:
  # - You're an auditor (admin)
  # - You're a manager of the event
  # - You're an organizer of the event (e.g. reader, member, etc.), but ALSO
  #   was the person who uploaded the check deposit.
  def view_image? = staff?(:read) || manager? || (reader? && record.created_by == user)

  def toggle_fronted? = staff?(:write)

  private

  def check_deposits_enabled? = record.event.plan.check_deposits_enabled?

end
