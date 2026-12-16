# frozen_string_literal: true

class Authz::CardGrant::PreAuthorizationPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || cardholder? || reader?
  alias_rule :clear_screenshots?, to: :show?

  # staff?(:write) first, as in Pundit: reader? is false for everyone once the org is deleted.
  def update? = staff?(:write) || cardholder? || reader?

  def organizer_approve? = staff?(:write) || manager?
  alias_rule :organizer_reject?, to: :organizer_approve?

  private

  def cardholder? = record.user == user

end
