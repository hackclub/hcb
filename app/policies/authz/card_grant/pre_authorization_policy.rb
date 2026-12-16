# frozen_string_literal: true

class Authz::CardGrant::PreAuthorizationPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || cardholder? || reader?
  alias_rule :clear_screenshots?, to: :show?

  def update? = staff?(:write) || cardholder? || reader?

  # Admins first: manager? answers false once the org is deleted.
  def organizer_approve? = staff?(:write) || manager?
  alias_rule :organizer_reject?, to: :organizer_approve?

  private

  def cardholder? = record.user == user

end
