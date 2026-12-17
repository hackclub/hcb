# frozen_string_literal: true

class RecurringDonationPolicy < ApplicationPolicy
  def create? = record.event.donation_page_available? && !record.event.demo_mode?

  def show? = true
  alias_rule :pay?, :finished?, to: :show?

  def update? = !record.canceled?
  alias_rule :cancel?, to: :update?
  # The cancel button on the org's donations page.
  alias_rule :cancel_for_donor?, to: :admin_or_manager?

  # The donor's details in the admin recurring donations popover.
  def admin_frame? = staff?(:write)

end
