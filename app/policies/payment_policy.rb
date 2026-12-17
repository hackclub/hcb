# frozen_string_literal: true

# Callers ask new? and create? about the org, and the rest about a payment.
class PaymentPolicy < ApplicationPolicy
  def show?
    return true if staff?(:read)
    return true if user.present? && record.legal_entity&.users&.exists?(id: user.id)

    user.present? && record.event.users.exists?(id: user.id)
  end

  # `with:` since `allowed_to?` would otherwise ask the org of this policy.
  def new? = allowed_to?(:new_payment?, record, with: EventPolicy)
  def create? = allowed_to?(:create_payment?, record, with: EventPolicy)

  # `with:` so a deleted org (nil) is still asked, and refused, as Pundit did.
  def cancel? = allowed_to?(:create_payment?, record.event, with: EventPolicy)
  alias_rule :retry?, to: :cancel?

  # Who may attach receipts to this record, through ReceiptablePolicy.
  def receiptable_upload?
    user&.admin? || OrganizerPosition.role_at_least?(user, record.event, :member)
  end

  # Who may delete a receipt attached to this record, through ReceiptPolicy.
  def receipt_destroy?
    OrganizerPosition.role_at_least?(user, record.event, :member)
  end

end
