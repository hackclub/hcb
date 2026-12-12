# frozen_string_literal: true

class LegalEntityPolicy < ApplicationPolicy
  def show?
    user.auditor? || member?
  end

  def replace?
    user.admin? || member?
  end

  # `create_from_tax_form` moves the entity's pending payments onto a new entity
  # owned solely by the caller, and it looks the entity up from a user-supplied id.
  # So this must be strict ownership, not replace?'s `admin? || member?`: an admin
  # who is not a member must not be able to redirect a stranger's pending payments.
  # Managed LEs can't do this because leaving a managed LE without a payee makes it
  # unusable.
  def switch?
    member? && !record.managed?
  end

  # Nobody but the taxpayer may see their TIN, not even the last four digits, and
  # not even an admin or an auditor. A linked managed entity's TIN is its linked
  # entity's, so it's that entity's members who may see it.
  def show_masked_tin?
    record.tax_entity.emails.include?(user.email)
  end

  # Whether a managed entity may take its tax information from this one.
  def link_as_tax_legal_entity?
    member? && !record.managed? && !record.archived?
  end

  def create?
    member?
  end

  def set_legal_entity?
    user.admin? || member?
  end

  private

  def member?
    record.emails.include?(user.email)
  end

end
