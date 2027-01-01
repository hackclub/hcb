# frozen_string_literal: true

class Payroll::InvoicePolicy < ApplicationPolicy
  def create? = contractor? || on_behalf?

  # Anyone who can see the contractor's page sees its invoices. The contractor
  # sees theirs from My Pay instead, never the page, which holds the org's own
  # comments about them.
  def show? = allowed_to?(:show?, record.payroll_position, with: Payroll::PositionPolicy)

  def on_behalf? = record.payroll_position.accepting_invoices? && reviewer?

  def approve? = reviewer?
  alias_rule :reject?, to: :approve?

  def cancel? = payee_member?

  # Asked by ReceiptablePolicy, which already lets the organization's members
  # upload: the contractor adds files to their own invoice without being one.
  # Only until the invoice is reviewed (Payroll::Invoice#locked?).
  def receiptable_upload? = payee_member?

  private

  # Only a member of the payee's legal entity submits invoices.
  def contractor? = record.payroll_position.accepting_invoices? && payee_member?

  def payee_member?
    return false if user.blank?

    legal_entity = record.payroll_position.payee.legal_entity
    legal_entity.present? && legal_entity.users.exists?(id: user.id)
  end

  # The contractor being paid, recognized as in PositionPolicy#onboarding?: a
  # member of the payee's legal entity, or the person the payee was invited as.
  def payee?
    return false if user.blank?

    payee_email = record.payroll_position.payee.email
    payee_member? || (payee_email.present? && user.email.casecmp?(payee_email))
  end

  # Never the contractor themselves.
  def reviewer? = !payee? && allowed_to?(:review?, record.payroll_position)

end
