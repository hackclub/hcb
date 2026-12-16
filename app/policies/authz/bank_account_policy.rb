# frozen_string_literal: true

class Authz::BankAccountPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read)
  def create? = staff?(:write)
  def update? = staff?(:write)
  def reauthenticate? = staff?(:write)

end
