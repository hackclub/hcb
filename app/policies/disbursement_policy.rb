# frozen_string_literal: true

class DisbursementPolicy < ApplicationPolicy
  def show? = staff?(:read)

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

  # Fronted money can be spent before the transfer settles, so a transfer is
  # only fronted into an org its requester manages (Disbursement.frontable?).
  def front? = manager?(record.destination_event)

  # The admin review page warns when a transfer's requester isn't on the
  # receiving org's team. Asked as the requester.
  def request_as_receiving_team? = reader?(record.destination_event)

  # `can_send?` allows a missing source so `new?` can render a blank form,
  # but a transfer can't be created without one.
  def create? = record.source_event.present? && can_send? && can_receive?

  def transfer_confirmation_letter? = staff?(:read) || reader?
  def cancel? = staff?(:write)
  def mark_fulfilled? = staff?(:write)
  def approve? = staff?(:write)
  def reject? = staff?(:write)
  def set_transaction_categories? = staff?(:write)

  # The transfer form's org pickers (asked with Disbursement in the org
  # search): every org to send from or to, searching orgs by ID, and every
  # org's balance.
  alias_rule :choose_any_organization?, :search_organizations_by_id?, :view_all_balances?, to: :admin?
  # Sending more than the source org has: orgs with no balance can still be
  # picked to send from, and a repayment of several transactions skips the
  # check on their total. DisbursementService::Create skips its own check for
  # admins too.
  alias_rule :skip_balance_check?, to: :admin?
  # The form's Admin step and section: the fee, each side's category and the
  # scheduled date. Auditors see them grayed out; only admins can set them.
  # A payment's category can be left blank, since each side's can be set
  # there instead.
  alias_rule :view_admin_options?, to: :auditor?
  alias_rule :set_admin_options?, :set_scheduled_date?, :leave_payment_category_blank?, to: :admin?
  # After sending, go back to the admin transfers list.
  alias_rule :return_to_admin_list?, to: :admin?
  # Mark fulfilled and Reject on a pending transfer's page.
  alias_rule :process_transfer?, to: :admin?

  # Attributes the transfer form may set. Asked about the Disbursement class.
  def permitted_attributes
    attrs = [
      :source_event_id,
      :event_id,
      :amount,
      :name,
      :scheduled_on,
      :transfer_type,
      :payment_category_slug, # only used by payments
      { repaid_ledger_item_ids: [] },
      { repaid_amounts: {} },
      { file: [] }
    ]
    attrs.push(:should_charge_fee, :source_transaction_category_slug, :destination_transaction_category_slug) if staff?(:write)

    attrs
  end

end
