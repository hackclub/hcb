# frozen_string_literal: true

class RecurringDonationPolicy < ApplicationPolicy
  def create? = record.event.donation_page_available? && !record.event.demo_mode?

  def show? = true
  alias_rule :pay?, :finished?, to: :show?

  def update? = !record.canceled?
  alias_rule :cancel?, to: :update?

  def restart?
    user&.admin? && record.canceled?
  end

end
