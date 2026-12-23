# frozen_string_literal: true

class Employee::PaymentPolicy < ApplicationPolicy
  # staff?(:write) as well as manager?, which is false for everyone, admins
  # included, once the org is deleted.
  def create? = employee? || staff?(:write) || manager?
  # Never the employee themselves, staff included, as in
  # Payroll::InvoicePolicy#approve?.
  def review? = !employee? && (staff?(:write) || manager?)
  def stub? = employee? || staff?(:write) || manager? || staff?(:read)

  private

  def membership_event = record.employee.event
  def employee? = record.employee.user == user

end
