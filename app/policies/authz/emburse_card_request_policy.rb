# frozen_string_literal: true

class Authz::EmburseCardRequestPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read)
  def export? = staff?(:read)

end
