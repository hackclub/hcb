# frozen_string_literal: true

class WirePolicy < ApplicationPolicy
  def new? = staff?(:read) || (record.event.present? && allowed_to?(:new_manual_transfer?, record.event))
  def show? = staff?(:read)
  # The Process button and the banner it sits in, and the UETR's link to the
  # SWIFT tracking lookup.
  alias_rule :view_processing_tools?, :look_up_swift_tracking?, to: :auditor?
  # The signed tracking link to share with the recipient.
  alias_rule :view_tracking_link?, to: :auditor_or_reader?
  # Asked with Wire: the note on the wire minimum that admins can bypass it.
  # Wire's create validation checks the bypass itself.
  alias_rule :view_minimum_bypass_note?, to: :admin?

  # Anyone holding the signed tracking link can also view it (see `WiresController#track`).
  def track?
    return false if user.nil?

    staff?(:read) || record.reimbursement_payout_holding&.report&.user == user
  end

  def create? = record.event.present? && allowed_to?(:create_manual_transfer?, record.event)
  def send_wire? = staff?(:write)
  # Rejecting puts the money back in the org's balance. Once a wire is approved
  # the money has left, so only admins can (the process page's "Reject as failed").
  def reject? = can_transfer? && (record.pending? || staff?(:write))
  def update? = staff?(:write) && record.pending?

  private

  # Without an org (it was deleted) nobody can.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
