# frozen_string_literal: true

class WiseTransferPolicy < ApplicationPolicy
  def new? = staff?(:read) || reader?
  def create? = can_transfer?
  def show? = staff?(:read)
  # The Process button and the banner it sits in.
  alias_rule :view_processing_tools?, to: :auditor?
  def approve? = staff?(:write)
  def reject? = staff?(:write)
  def edit? = staff?(:write) && (record.pending? || record.approved?)
  def update? = staff?(:write) && (record.pending? || record.approved?)
  def mark_sent? = staff?(:write)
  def mark_failed? = staff?(:write)

  def generate_quote? = staff?(:read) || (user.present? && user.events.any?)

  # Attributes a transfer form may set. Asked about the WiseTransfer class.
  def permitted_attributes
    attrs = [:memo,
             :amount,
             :payment_for,
             :recipient_name,
             :recipient_email,
             :account_number,
             :institution_number,
             :branch_number,
             :recipient_country,
             :currency,
             :address_line1,
             :address_line2,
             :address_city,
             :address_postal_code,
             :address_state,
             :wise_id,
             :wise_recipient_id,
             { file: [] }] + WiseTransfer.recipient_information_accessors
    attrs << :usd_amount if staff?(:write)

    attrs
  end

  private

  # Without an org (it was deleted) nobody can.
  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
