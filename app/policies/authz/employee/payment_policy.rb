# frozen_string_literal: true

class Authz::Employee::PaymentPolicy < Authz::ApplicationPolicy
  def create? = employee? || staff?(:write) || manager?
  def review? = staff?(:write) || manager?
  def stub? = employee? || staff?(:write) || manager? || staff?(:read)

  private

  def membership_event = record.employee.event
  def employee? = record.employee.user == user

end
