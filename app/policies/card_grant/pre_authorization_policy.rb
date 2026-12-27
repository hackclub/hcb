# frozen_string_literal: true

class CardGrant::PreAuthorizationPolicy < ApplicationPolicy
  def show? = staff?(:read) || cardholder? || reader?
  # The fraud check's rating, reasoning and extracted prices.
  alias_rule :view_pre_authorization_details?, to: :auditor_or_reader?

  # The grantee fills it in. Their org only reviews it.
  def update? = staff?(:write) || cardholder?
  alias_rule :clear_screenshots?, to: :update?

  def organizer_approve? = staff?(:write) || manager?
  alias_rule :organizer_reject?, to: :organizer_approve?

  private

  def cardholder? = record.user == user

end
