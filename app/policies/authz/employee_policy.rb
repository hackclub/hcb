# frozen_string_literal: true

class Authz::EmployeePolicy < Authz::ApplicationPolicy
  def new? = staff?(:write) || reader?
  def create? = !record.event.demo_mode && manager?
  def show? = reader? || staff?(:write) || staff?(:read) || employee?
  def onboard? = staff?(:write)
  def terminate? = staff?(:write) || manager?
  def destroy? = (staff?(:write) || manager?) && record.onboarding?

  private

  def employee? = record.user == user

end
