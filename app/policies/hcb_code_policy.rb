# frozen_string_literal: true

class HcbCodePolicy < ApplicationPolicy
  def show? = staff?(:read) || present_in_events? || (record.stripe_cardholder.present? && record.stripe_cardholder.user == user)
  def update? = gte_member_in_events?
  def comment? = gte_member_in_events?
  def attach_receipt? = staff?(:write) || gte_member_in_events? || user_made_purchase?
  def send_receipt_sms? = staff?(:write)
  def dispute? = gte_member_in_events?

  # `user` is nil for signed out requests, and a charge whose cardholder can't
  # be resolved has a nil owner, so without the first clause the two compare
  # equal and an anonymous request is treated as the purchaser.
  def user_made_purchase? = user.present? && record.stripe_card? && record.stripe_cardholder&.user == user

  # Who may attach receipts to this code, through ReceiptablePolicy: members of
  # any event the code is on, plus the cardholder, who need not be a member.
  alias_rule :receiptable_upload?, to: :attach_receipt?

  # Who may delete a receipt attached to this code, through ReceiptPolicy.
  def receipt_destroy? = member?

  private

  def present_in_events? = record.events.any? { |event| reader?(event) }

  # if users have permissions greater than or equal to member in events
  def gte_member_in_events?
    return false if user.nil? # don't run checks if the user isn't signed in

    staff?(:write) || record.events.any? { |event| member?(event) }
  end

end
