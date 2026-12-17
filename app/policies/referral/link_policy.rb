# frozen_string_literal: true

class Referral::LinkPolicy < ApplicationPolicy
  def show? = true
  def create? = staff?(:read)

end
