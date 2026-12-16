# frozen_string_literal: true

class Authz::LegalEntityPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || in_entity?

  def replace? = staff?(:write) || in_entity?
  alias_rule :set_legal_entity?, to: :replace?

  # `create_from_tax_form` moves the entity's pending payments onto a new
  # entity owned only by the caller, looked up from a user-supplied id, so
  # this is strict ownership: an admin who isn't in the entity can't redirect
  # someone else's pending payments. Managed entities can't, as leaving one
  # without a payee makes it unusable.
  def switch? = in_entity? && !record.managed?

  # Nobody but the taxpayer sees their TIN, not even the last four digits,
  # and not even an admin or an auditor.
  def show_masked_tin? = in_entity?

  def create? = in_entity?

  private

  def in_entity? = user.present? && record.emails.include?(user.email)

end
