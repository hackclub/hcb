# frozen_string_literal: true

class StripeCardPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read) || reader? || grantee?
  def shipping? = staff?(:read) || reader?
  def transactions? = staff?(:read) || reader? || cardholder?

  def freeze? = admin_or_manager? || member_and_cardholder? || locked_out_cardholder? || grantee?

  def defrost?
    return false if record.event&.financially_frozen?
    return false if record.user.locked?
    return false if record.last_frozen_by.present? && record.last_frozen_by != user && !admin_or_manager?

    freeze?
  end

  def update? = admin_or_manager? || member_and_cardholder?
  def cancel? = admin_or_manager? || member_and_cardholder? || locked_out_cardholder?

  def activate? = (staff?(:write) || member_and_cardholder?) && !record.canceled? && !record.event&.financially_frozen?

  def ephemeral_keys?
    return false if record.card_grant&.pre_authorization&.unauthorized?
    return false if user && record.event&.two_factor_authentication_overdue_for?(user)

    cardholder?
  end

  def enable_cash_withdrawal? = staff?(:write)

  private

  # Admins outside the org check, as in Pundit: a card on a deleted org has no org.
  def admin_or_manager? = staff?(:write) || manager?

  def member_and_cardholder? = member? && cardholder?
  def cardholder? = record.user == user
  def grantee? = cardholder? && record.card_grant.present?

  # Losing access to the organization for not enabling two-factor
  # authentication shouldn't stop a cardholder from freezing or cancelling
  # their own lost card.
  def locked_out_cardholder?
    cardholder? && record.event.present? && record.event.two_factor_authentication_overdue_for?(user) && record.event.organizer_positions.exists?(user:)
  end

end
