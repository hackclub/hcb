# frozen_string_literal: true

class Governance::Admin::Transfer::LimitPolicy < ApplicationPolicy
  # A method, not an alias, so edit? follows it. An admin impersonating a
  # superadmin can't change transfer limits.
  def update? = superadmin?
  def history? = staff?(:write)

end
