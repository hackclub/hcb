# frozen_string_literal: true

module Payroll
  class InvoicePolicy < ApplicationPolicy
    def new?
      contractor? || on_behalf?
    end

    def create?
      contractor? || on_behalf?
    end

    # Anyone who can see the contractor's page can see its invoices, and so can
    # the contractor: the page holds the comment thread between them and the
    # organization, even though they can't see the rest of the contractor's page.
    def show?
      payee? || Payroll::PositionPolicy.new(user, record.payroll_position).show?
    end

    def on_behalf?
      record.payroll_position.onboarded? && reviewer?
    end

    def approve?
      reviewer?
    end

    def reject?
      reviewer?
    end

    def cancel?
      payee_member?
    end

    private

    # Only a member of the legal entity the position's payee belongs to may
    # submit invoices against it.
    def contractor?
      record.payroll_position.onboarded? && payee_member?
    end

    def payee_member?
      return false if user.blank?

      legal_entity = record.payroll_position.payee.legal_entity
      legal_entity.present? && legal_entity.users.exists?(id: user.id)
    end

    # Whether the user is the contractor being paid, recognized the same way as
    # Payroll::PositionPolicy#onboarding?: a member of the payee's legal entity,
    # or the person the payee was invited as (who may not have joined it).
    def payee?
      return false if user.blank?

      payee_email = record.payroll_position.payee.email
      payee_member? || (payee_email.present? && user.email.casecmp?(payee_email))
    end

    # Reviewing (approving/rejecting) an invoice is gated by the same permission
    # as reviewing the underlying position, and never by the contractor themselves.
    def reviewer?
      !payee? && Payroll::PositionPolicy.new(user, record.payroll_position).review?
    end

  end
end
