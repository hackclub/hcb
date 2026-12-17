# frozen_string_literal: true

class PaypalTransferPolicy < ApplicationPolicy
  def approve? = staff?(:write)
  def reject? = can_transfer?
  def mark_failed? = staff?(:write)
  # The Process button and the banner it sits in.
  alias_rule :view_processing_tools?, to: :auditor?

  private

  # Without an org (it was deleted) nobody can. Pundit refused here too.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
