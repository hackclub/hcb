# frozen_string_literal: true

# Callers ask new? and create? about the org, and the rest about a payment.
class PaymentPolicy < ApplicationPolicy
  def show?
    return true if staff?(:read)
    return true if user.present? && record.legal_entity&.users&.exists?(id: user.id)

    user.present? && record.event.users.exists?(id: user.id) && !record.event.two_factor_authentication_overdue_for?(user)
  end

  # `with:` since `allowed_to?` would otherwise ask the org of this policy.
  def new? = allowed_to?(:new_payment?, record, with: EventPolicy)
  def create? = allowed_to?(:create_payment?, record, with: EventPolicy)

  # `with:` so a deleted org (nil) is still asked, and refused.
  def cancel? = allowed_to?(:manage_payments?, record.event, with: EventPolicy)
  def retry? = cancel? && !record.event.financially_frozen?

end
