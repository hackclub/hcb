# frozen_string_literal: true

class Authz::PayeePolicy < Authz::ApplicationPolicy
  # Asked about the org. `with:` since `allowed_to?` would otherwise ask the
  # org of this policy.
  def index? = allowed_to?(:create_payment?, record, with: Authz::EventPolicy)

  # `with:` so a deleted org (nil) is still asked, and refused, as Pundit did.
  def create? = allowed_to?(:create_payment?, record.event, with: Authz::EventPolicy)

  def update? = staff?(:write) || manager?
  alias_rule :archive?, to: :update?

  def choose_legal_entity? = user.present? && (staff?(:read) || user.email == record.email)
  def set_legal_entity? = record.legal_entity.nil? && user.present? && (staff?(:write) || user.email == record.email)
  def link_tax_legal_entity? = record.managed? && !record.legal_entity.linked_tax_legal_entity? && user.present? && user.email == record.email

end
