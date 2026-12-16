# frozen_string_literal: true

class Authz::ApiTokenPolicy < Authz::ApplicationPolicy
  secret :token, :refresh_token

  def make_eternal? = staff?(:write)

end
