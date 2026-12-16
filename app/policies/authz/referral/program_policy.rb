# frozen_string_literal: true

class Authz::Referral::ProgramPolicy < Authz::ApplicationPolicy
  def create? = staff?(:read)

end
