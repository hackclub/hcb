# frozen_string_literal: true

class Api::V3::EventPolicy < ApplicationPolicy
  def show? = record.publicly_visible?
  def transactions? = record.publicly_visible?
  def donations? = record.publicly_visible?
  def transfers? = record.publicly_visible?
  def invoices? = record.publicly_visible?
  def ach_transfers? = record.publicly_visible?
  def checks? = record.publicly_visible?
  def card_charges? = record.publicly_visible?
  def cards? = record.publicly_visible?
  def wire_transfers? = record.publicly_visible?
  def wise_transfers? = record.publicly_visible?
  def check_deposits? = record.publicly_visible?
  def reimbursed_expenses? = record.publicly_visible?
  def hcb_fees? = record.publicly_visible?

  def create_stripe_card? = admin_or_user? && is_not_demo_mode?
  def admin_or_user? = admin? || user?
  def user? = reader?
  def is_not_demo_mode? = !record.demo_mode?

  private

  def membership_event = record

end
