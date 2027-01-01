# frozen_string_literal: true

# Callers ask new? and create? about the org, and the rest about a payment.
class PaymentPolicy < ApplicationPolicy
  def show?
    return true if staff?(:read)
    return true if user.present? && record.legal_entity&.users&.exists?(id: user.id)

    user.present? && record.event.users.exists?(id: user.id)
  end

  # v4 is for the org's team. Recipients see what they're paid on the web.
  def show_in_v4? = auditor_or_reader?

  # `with:` since `allowed_to?` would otherwise ask the org of this policy.
  def new? = allowed_to?(:new_payment?, record, with: EventPolicy)
  def create? = allowed_to?(:create_payment?, record, with: EventPolicy)

  # Nobody manages the payments of a deleted org (nil).
  def cancel? = record.event.present? && allowed_to?(:manage_payments?, record.event, with: EventPolicy)
  def retry? = cancel? && !record.event.financially_frozen?

end
