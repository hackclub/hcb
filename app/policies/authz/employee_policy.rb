# frozen_string_literal: true

class Authz::EmployeePolicy < Authz::ApplicationPolicy
  def new? = reader?
  def create? = !record.event.demo_mode && manager?
  def show? = reader? || staff?(:read) || employee?
  def onboard? = staff?(:write)
  def terminate? = manager?
  def destroy? = manager? && record.onboarding?

  private

  def employee? = record.user == user

end
