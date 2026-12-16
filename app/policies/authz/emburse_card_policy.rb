# frozen_string_literal: true

class Authz::EmburseCardPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)
  def show? = reader? || staff?(:read)

end
