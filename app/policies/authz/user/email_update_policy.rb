# frozen_string_literal: true

class Authz::User::EmailUpdatePolicy < Authz::ApplicationPolicy
  def verify? = staff?(:write) || (user.present? && record.user == user)
  alias_rule :authorize_change?, to: :verify?

end
