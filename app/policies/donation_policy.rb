# frozen_string_literal: true

class DonationPolicy < ApplicationPolicy
  def index? = staff?(:read)

  def show? = reader? || staff?(:read)
  alias_rule :export?, :export_donors?, to: :show?
  # The last four digits of the card the donor paid with.
  alias_rule :view_card_number?, to: :auditor_or_reader?
  # "Edit donor" in the transaction menu. Saving needs update?.
  alias_rule :view_edit_donor_button?, to: :admin_or_member?

  # Admins pass create? and update? even when the donation's org is gone.
  def create? = reader? || staff?(:write)
  alias_rule :payment_intent?, to: :create?

  def start_donation? = record.event.donation_page_available?
  def make_donation? = record.event.donation_page_available? && !record.event.demo_mode?

  def update? = manager? || staff?(:write)

  # The donor's name (even when anonymous), email and card expiry.
  alias_rule :view_donor_details?, to: :auditor_or_reader?

  def update_email? = staff?(:write)
  alias_rule :resend_receipt?, :refund?, to: :update_email?

  def receipt?
    update? && (record.in_transit? || record.deposited?)
  end

end
