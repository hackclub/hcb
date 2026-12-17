# frozen_string_literal: true

class GSuite::RevocationPolicy < ApplicationPolicy
  def create? = staff?(:write)
  def destroy? = staff?(:write)

end
