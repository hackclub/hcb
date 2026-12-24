# frozen_string_literal: true

class StripeCardPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read) || reader? || grantee?
  def shipping? = staff?(:read) || reader?
  def transactions? = staff?(:read) || reader? || cardholder?

  # On a card charge: the merchant, the charge method and the decline reason
  # for the team and the cardholder, and the card network's verification data
  # for the team.
  def view_charge_details? = auditor_or_reader? || cardholder?
  alias_rule :view_verification_data?, to: :auditor_or_reader?

  # The cardholder's shipping and billing address.
  # A person's own information, so its own rule.
  def view_cardholder_address? = staff?(:read) || cardholder?

  # Whether a grant card opens on its own page. Everyone else goes to the
  # grant: StripeCardsController#show and PopoverHelper#stripe_card_popover_data.
  alias_rule :open_grant_card_page?, to: :auditor?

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
  # Charges at merchants HCB blocks for everyone aren't declined on an admin's
  # card. Asked as the cardholder.
  alias_rule :buy_from_blocked_merchants?, to: :admin?

  # For the card's team: the last four digits of a card that isn't the
  # viewer's, and the merchant's details on a ledger item's card charge (the
  # view adds the charge's author).
  alias_rule :view_card_number?, :view_merchant_details?, to: :auditor_or_reader?

  private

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
