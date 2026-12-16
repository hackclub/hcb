# frozen_string_literal: true

class PunditLegacy::StripeCardPolicy < ::ApplicationPolicy
  def index?
    user&.auditor?
  end

  def shipping?
    user&.auditor? || OrganizerPosition.role_at_least?(user, record.event, :reader)
  end

  def freeze?
    admin_or_manager? || member_and_cardholder? || grantee?
  end

  def defrost?
    return false if record.event&.financially_frozen?
    return false if record.user.locked?
    return false if record.last_frozen_by.present? && record.last_frozen_by != user && !admin_or_manager?

    freeze?
  end

  def cancel?
    admin_or_manager? || member_and_cardholder?
  end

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

  def activate?
    (user&.admin? || member_and_cardholder?) && !record.canceled? && !record.event&.financially_frozen?
  end

  def show?
    user&.auditor? || OrganizerPosition.role_at_least?(user, record.event, :reader) || grantee?
  end

  def edit?
    admin_or_manager? || member_and_cardholder?
  end

  def update?
    admin_or_manager? || member_and_cardholder?
  end

  def transactions?
    user&.auditor? || OrganizerPosition.role_at_least?(user, record.event, :reader) || cardholder?
  end

  def ephemeral_keys?
    return false if record.card_grant&.pre_authorization&.unauthorized?

    cardholder?
  end

  def enable_cash_withdrawal?
    user&.admin?
  end

  private

  def can_replace?
    return false if record.card_grant.present?
    return false if record.event&.financially_frozen?
    return false if record.user&.locked?

    # Including the freeze on the card an unactivated replacement replaces,
    # which replacing it would otherwise escape
    frozen_by = record.effective_frozen_by
    return false if frozen_by.present? && frozen_by != user && !admin_or_manager?

    user&.admin? || member_and_cardholder?
  end

  def member_and_cardholder?
    member? && cardholder?
  end

  def member?
    OrganizerPosition.role_at_least?(user, record.event, :member)
  end

  def cardholder?
    record.user == user
  end

  def admin_or_manager?
    user&.admin? || OrganizerPosition.role_at_least?(user, record.event, :manager)
  end

  def grantee?
    cardholder? && record.card_grant
  end

end
