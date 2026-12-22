# frozen_string_literal: true

class HcbCodePolicy < ApplicationPolicy
  def show? = staff?(:read) || present_in_events? || (record.stripe_cardholder.present? && record.stripe_cardholder.user == user)
  def update? = gte_member_in_events?
  def comment? = gte_member_in_events?
  def attach_receipt? = staff?(:write) || gte_member_in_events? || user_made_purchase?
  def send_receipt_sms? = staff?(:write)
  def dispute? = gte_member_in_events?
  alias_rule :view_admin_only_comments?, to: :auditor?

  # `user` is nil for signed out requests, and a charge whose cardholder can't
  # be resolved has a nil owner, so without the first clause the two compare
  # equal and an anonymous request is treated as the purchaser.
  def user_made_purchase? = user.present? && record.stripe_card? && StripeCardholder.where(user:).exists? && record.stripe_cardholder&.user == user
  alias_rule :receiptable_upload?, to: :user_made_purchase?

  # These two ask about every org the transaction is on.
  #
  # A memo with its link, popover and rename controls (others see plain text),
  # including a card grant's memo on a ledger row (others get a link to the
  # grant's spending page). Its own org first: ledger rows ask this for every
  # transaction, and that skips loading the others for the org's team.
  def view_memo_details? = staff?(:read) || reader?(record.event) || present_in_events?
  # Pinning, flagging, disputing and the other items in the transaction's
  # menu. Linking a repayment is checked on its own.
  def use_transaction_menu? = gte_member_in_events?

  private

  def present_in_events? = record.events.any? { |event| reader?(event) }

  # if users have permissions greater than or equal to member in events
  def gte_member_in_events?
    return false if user.nil? # don't run checks if the user isn't signed in

    staff?(:write) || record.events.any? { |event| member?(event) }
  end

end
