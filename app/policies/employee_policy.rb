# frozen_string_literal: true

class EmployeePolicy < ApplicationPolicy
  # staff?(:write) as well as the role checks, as in Pundit: they're false for
  # everyone, admins included, once the org is deleted.
  def new? = staff?(:write) || reader?
  def create? = !record.event.demo_mode && manager?
  def show? = reader? || staff?(:write) || staff?(:read) || employee?
  def onboard? = staff?(:write)
  def terminate? = staff?(:write) || manager?
  def destroy? = (staff?(:write) || manager?) && record.onboarding?
  # After terminating or deleting an employee, admins go back to the admin
  # employees list.
  alias_rule :return_to_admin_list?, to: :admin?

  private

  def employee? = record.user == user

end
