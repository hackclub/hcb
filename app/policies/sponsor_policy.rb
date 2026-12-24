# frozen_string_literal: true

class SponsorPolicy < ApplicationPolicy
  # The record is the Sponsor class here, so there's no event to check a role against.
  def index? = staff?(:read)

  # sponsors can never be seen in transparency mode
  def show? = staff?(:read) || reader?
  def new? = admin_or_member?
  def create? = admin_or_member?
  def edit? = admin_or_member?
  def update? = admin_or_member?
  def destroy? = admin_or_manager?
  # The org picker on the sponsor form. Asked about the Sponsor class.
  alias_rule :choose_organization?, to: :auditor?

  # Attributes a sponsor form may set. Asked about the Sponsor class.
  def permitted_attributes
    attrs = [
      :name,
      :contact_email,
      :address_line1,
      :address_line2,
      :address_city,
      :address_state,
      :address_postal_code,
      :address_country,
      :id
    ]

    attrs << :event_id if staff?(:write)

    attrs
  end

  private

  def membership_event = record&.event

end
