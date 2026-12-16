# frozen_string_literal: true

class Authz::Column::AccountNumberPolicy < Authz::ApplicationPolicy
  # Auditors don't usually create, but account numbers are created on demand
  # during page load.
  def create? = (staff?(:read) || manager?) && record.event.plan.account_number_enabled? && !record.event.demo_mode?
  def update? = staff?(:write)

end
