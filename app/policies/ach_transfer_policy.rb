# frozen_string_literal: true

class AchTransferPolicy < ApplicationPolicy
  sensitive :account_number, :routing_number, with: :view_account_routing_numbers?

  def index? = staff?(:read)
  def new? = staff?(:read) || reader?
  def create? = can_transfer? && !record.event.demo_mode
  def show? = staff?(:read)
  def view_account_routing_numbers? = staff?(:write) || manager?
  def cancel? = can_transfer?
  def transfer_confirmation_letter? = can_transfer?
  def approve? = staff?(:write)
  def reject? = staff?(:write)
  def toggle_speed? = staff?(:write)
  def update? = staff?(:write) && record.pending?
  def reverse? = staff?(:write)

  private

  def can_transfer? = record.event.present? && allowed_to?(:create_transfer?, record.event)

end
