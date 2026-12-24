# frozen_string_literal: true

class RecurringDonationPolicy < ApplicationPolicy
  def create? = record.event.donation_page_available? && !record.event.demo_mode?

  def show? = true
  alias_rule :pay?, :finished?, to: :show?

  def update? = !record.canceled?
  alias_rule :cancel?, to: :update?
  # The cancel button on the org's donations page.
  alias_rule :cancel_for_donor?, to: :admin_or_manager?

  # The admin recurring donations popover: the donor's name (even when
  # anonymous), email and card. A person's own information, so its own rule.
  def view_donor_popover? = staff?(:write)

  def restart? = staff?(:write) && record.canceled?

end
