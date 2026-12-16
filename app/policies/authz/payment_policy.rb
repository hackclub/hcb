# frozen_string_literal: true

# Callers ask new? and create? about the org, and the rest about a payment.
class Authz::PaymentPolicy < Authz::ApplicationPolicy
  def show?
    return true if staff?(:read)
    return true if user.present? && record.legal_entity&.users&.exists?(id: user.id)

    user.present? && record.event.users.exists?(id: user.id)
  end

  # `with:` since `allowed_to?` would otherwise ask the org of this policy.
  def new? = allowed_to?(:new_payment?, record, with: Authz::EventPolicy)
  def create? = allowed_to?(:create_payment?, record, with: Authz::EventPolicy)

  # `with:` so a deleted org (nil) is still asked, and refused, as Pundit did.
  def cancel? = allowed_to?(:create_payment?, record.event, with: Authz::EventPolicy)
  alias_rule :retry?, to: :cancel?

end
