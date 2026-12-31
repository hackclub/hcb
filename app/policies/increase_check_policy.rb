# frozen_string_literal: true

class IncreaseCheckPolicy < ApplicationPolicy
  # Nobody, as under Pundit, where ApplicationPolicy#show? answered false. v4's
  # GET /checks/:id asks it; without the rule that raises UnknownRule (a 500)
  # instead of answering 403.
  def show? = false
  def new? = staff?(:read) || reader?
  # The Process button and the banner it sits in.
  alias_rule :view_processing_tools?, to: :auditor?
  def create? = can_transfer?
  def update? = staff?(:write) && record.pending? && record.payment_attempt.nil? && record.employee_payment.nil?
  def approve? = staff?(:write)
  def stop? = can_transfer? && record.can_stop?
  def reject? = can_transfer?

  private

  # Without an org (it was deleted) nobody can.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
