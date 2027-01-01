# frozen_string_literal: true

class PayeePolicy < ApplicationPolicy
  # The picker only lives on the new payment and new contractor forms, both of
  # which a frozen org can't open, so `create_payment?` refusing frozen orgs
  # here (and in PayeesController#check_email) is intended.
  #
  # Asked about the org. `with:` since `allowed_to?` would otherwise ask the
  # org of this policy.
  def index? = allowed_to?(:create_payment?, record, with: EventPolicy)

  # v4 only. What the team already sees of a payee on its payments.
  def show? = auditor_or_reader?

  # `with:` so a deleted org (nil) is still asked, and refused.
  def create? = allowed_to?(:create_payment?, record.event, with: EventPolicy)

  def update? = staff?(:write) || manager?
  alias_rule :archive?, to: :update?

  def choose_legal_entity? = user.present? && (staff?(:read) || user.email == record.email)
  def set_legal_entity? = record.legal_entity.nil? && user.present? && (staff?(:write) || user.email == record.email)
  def link_tax_legal_entity? = record.managed? && !record.legal_entity.linked_tax_legal_entity? && user.present? && user.email == record.email

end
