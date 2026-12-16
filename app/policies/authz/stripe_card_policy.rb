# frozen_string_literal: true

class Authz::StripeCardPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read) || reader? || grantee?
  def shipping? = staff?(:read) || reader?
  def transactions? = staff?(:read) || reader? || cardholder?

  def freeze? = admin_or_manager? || member_and_cardholder? || grantee?

  def defrost?
    return false if record.event&.financially_frozen?
    return false if record.user.locked?
    return false if record.last_frozen_by.present? && record.last_frozen_by != user && !admin_or_manager?

    freeze?
  end

  def update? = admin_or_manager? || member_and_cardholder?
  alias_rule :cancel?, to: :update?

  # For damaged cards.
  def replace?
    return false if record.canceled?
    # An unactivated card shares its number with the card it replaces, which
    # replacing it again would leave active (StripeCard#activate! cancels only the card it replaces)
    return false unless record.initially_activated?
    return false if record.live_replacement?

    can_replace?
  end

  def replace_lost_or_stolen?
    return false if record.canceled?

    can_replace?
  end

  def replace_expired?
    return false unless record.replaceable_for_expiration?

    can_replace?
  end

  def activate? = (staff?(:write) || member_and_cardholder?) && !record.canceled? && !record.event&.financially_frozen?

  def ephemeral_keys?
    return false if record.card_grant&.pre_authorization&.unauthorized?

    cardholder?
  end

  def enable_cash_withdrawal? = staff?(:write)

  private

  def can_replace?
    return false if record.card_grant.present?
    return false if record.event&.financially_frozen?
    return false if record.user&.locked?

    # Including the freeze on the card an unactivated replacement replaces,
    # which replacing it would otherwise escape
    frozen_by = record.effective_frozen_by
    return false if frozen_by.present? && frozen_by != user && !admin_or_manager?

    staff?(:write) || member_and_cardholder?
  end

  # Admins outside the org check, as in Pundit: a card on a deleted org has no org.
  def admin_or_manager? = staff?(:write) || manager?

  def member_and_cardholder? = member? && cardholder?
  def cardholder? = record.user == user
  def grantee? = cardholder? && record.card_grant.present?

end
