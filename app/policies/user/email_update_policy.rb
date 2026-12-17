# frozen_string_literal: true

class User::EmailUpdatePolicy < ApplicationPolicy
  secret :authorization_token, :verification_token

  def verify? = staff?(:write) || (user.present? && record.user == user)
  alias_rule :authorize_change?, to: :verify?

end
