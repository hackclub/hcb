# frozen_string_literal: true

class Authz::Employee::PaymentPolicy < Authz::ApplicationPolicy
  # staff?(:write) as well as manager?, as in Pundit: manager? is false for
  # everyone, admins included, once the org is deleted.
  def create? = employee? || staff?(:write) || manager?
  def review? = staff?(:write) || manager?
  def stub? = employee? || staff?(:write) || manager? || staff?(:read)

  private

  def membership_event = record.employee.event
  def employee? = record.employee.user == user

end
