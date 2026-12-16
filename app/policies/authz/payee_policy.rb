# frozen_string_literal: true

class Authz::PayeePolicy < Authz::ApplicationPolicy
  # Asked about the org. `with:` since `allowed_to?` would otherwise ask the
  # org of this policy.
  def index? = allowed_to?(:create_payment?, record, with: Authz::EventPolicy)

  def create? = allowed_to?(:create_payment?, record.event)

  def update? = manager?
  alias_rule :archive?, to: :update?

  def choose_legal_entity? = user.present? && (staff?(:read) || user.email == record.email)
  def set_legal_entity? = record.legal_entity.nil? && user.present? && (staff?(:write) || user.email == record.email)

end
