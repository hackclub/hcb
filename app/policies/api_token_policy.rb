# frozen_string_literal: true

class ApiTokenPolicy < ApplicationPolicy
  secret :token, :refresh_token, :previous_refresh_token

  def make_eternal? = staff?(:write)

end
