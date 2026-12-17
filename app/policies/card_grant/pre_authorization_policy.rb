# frozen_string_literal: true

class CardGrant::PreAuthorizationPolicy < ApplicationPolicy
  def show? = staff?(:read) || cardholder? || reader?
  alias_rule :clear_screenshots?, to: :show?

  # staff?(:write) as well as reader?, which is false for everyone, admins
  # included, once the org is deleted.
  def update? = staff?(:write) || cardholder? || reader?

  def organizer_approve? = staff?(:write) || manager?
  alias_rule :organizer_reject?, to: :organizer_approve?

  private

  def cardholder? = record.user == user

end
