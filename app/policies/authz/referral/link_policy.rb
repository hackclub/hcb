# frozen_string_literal: true

class Authz::Referral::LinkPolicy < Authz::ApplicationPolicy
  def show? = true
  def create? = staff?(:read)

end
