# frozen_string_literal: true

class Referral::ProgramPolicy < ApplicationPolicy
  def create? = staff?(:read)

end
