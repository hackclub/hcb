# frozen_string_literal: true

class OauthApplicationPolicy < ApplicationPolicy
  def revoke_tokens? = staff?(:write)

end
