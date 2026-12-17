# frozen_string_literal: true

class Event::TerminationRequestPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read)

  # Only a contract signee can ask HCB to terminate the organization, since
  # they are the ones bound by the fiscal sponsorship agreement. Admins get
  # no shortcut here: terminating is the organization's decision to make.
  def create? = signee?

  def withdraw? = record.pending? && signee?

  def close? = staff?(:write)
  def reopen? = staff?(:write)

  private

  def signee?
    return false unless user

    OrganizerPosition.find_by(event: record.event, user:)&.is_signee? || false
  end

end
