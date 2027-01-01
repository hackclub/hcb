# frozen_string_literal: true

class AchTransferPolicy < ApplicationPolicy
  sensitive :account_number, :routing_number, with: :view_account_routing_numbers?

  def index? = staff?(:read)
  def new? = staff?(:read) || (record.event.present? && allowed_to?(:new_manual_transfer?, record.event))
  def create? = record.event.present? && allowed_to?(:create_manual_transfer?, record.event)
  def show? = staff?(:read)
  def view_account_routing_numbers? = staff?(:write) || manager?
  # The recipient's phone number and bank name.
  alias_rule :view_recipient_details?, to: :auditor_or_reader?
  # The Process button and the banner it sits in.
  alias_rule :view_processing_tools?, to: :auditor?
  def cancel? = can_transfer?
  def transfer_confirmation_letter? = can_transfer?
  def approve? = staff?(:write)
  def reject? = staff?(:write)
  def toggle_speed? = staff?(:write)
  def update? = staff?(:write) && record.pending?
  def reverse? = staff?(:write)

  # Attributes the transfer form may set. Asked about the AchTransfer class.
  def permitted_attributes
    attrs = [:routing_number, :account_number, :recipient_email, :bank_name, :recipient_name, :amount_money, :payment_for, :send_email_notification, { file: [] }, :payment_recipient_id, :invoiced_at]
    attrs << :scheduled_on if staff?(:write)

    attrs
  end

  private

  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
