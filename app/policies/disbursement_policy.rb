# frozen_string_literal: true

class DisbursementPolicy < ApplicationPolicy
  def show? = staff?(:read)

  # Readable by anyone with read access to either side of the transfer.
  def show_in_v4?
    user&.auditor? ||
      OrganizerPosition.role_at_least?(user, record.source_event, :reader) ||
      OrganizerPosition.role_at_least?(user, record.destination_event, :reader)
  end

  def can_send?(role: :manager)
    return true if staff?(:write)
    return true if record.source_event.nil?

    role?(record.source_event, role)
  end

  def can_receive?(role: :manager)
    return true if staff?(:write)
    return true if record.source_event&.plan&.unrestricted_disbursements_enabled?
    return true if record.destination_event.nil?
    # Anyone can send to a transparent organization, listed or not; private
    # organizations still require a role.
    return true if record.destination_event.accepts_public_transfers?

    role?(record.destination_event, role)
  end

  def new? = staff?(:read) || (can_send?(role: :reader) && can_receive?(role: :reader))
  alias_rule :event_search?, to: :new?

  # Picking a transaction to repay means browsing the destination's ledger,
  # which is public for transparent organizations (see EventPolicy#ledger?).
  def repay? = record.destination_event&.accepts_public_transfers? || reader?(record.destination_event)

  # `can_send?` allows a missing source so `new?` can render a blank form,
  # but a transfer can't be created without one.
  def create? = record.source_event.present? && can_send? && can_receive?

  def transfer_confirmation_letter? = staff?(:read) || reader?
  def cancel? = staff?(:write)
  def mark_fulfilled? = staff?(:write)
  def approve? = staff?(:write)
  def reject? = staff?(:write)
  def set_transaction_categories? = staff?(:write)

end
