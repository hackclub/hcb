# frozen_string_literal: true

class Authz::Api::EventPolicy < Authz::ApplicationPolicy
  def show? = record.is_public?
  def transactions? = record.is_public?
  def donations? = record.is_public?
  def transfers? = record.is_public?
  def invoices? = record.is_public?
  def ach_transfers? = record.is_public?
  def checks? = record.is_public?
  def card_charges? = record.is_public?
  def cards? = record.is_public?
  def wire_transfers? = record.is_public?
  def wise_transfers? = record.is_public?
  def check_deposits? = record.is_public?
  def reimbursed_expenses? = record.is_public?
  def hcb_fees? = record.is_public?

  def create_stripe_card? = admin_or_user? && is_not_demo_mode?
  def admin_or_user? = admin? || user?
  def admin? = staff?(:write)
  def user? = reader?
  def is_not_demo_mode? = !record.demo_mode?

  private

  def membership_event = record

end
