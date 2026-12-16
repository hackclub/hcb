# frozen_string_literal: true

class Authz::SponsorPolicy < Authz::ApplicationPolicy
  # The record is the Sponsor class here, so there's no event to check a role against.
  def index? = staff?(:read)

  # sponsors can never be seen in transparency mode
  def show? = staff?(:read) || reader?
  def new? = admin_or_member?
  def create? = admin_or_member?
  def edit? = admin_or_member?
  def update? = admin_or_member?
  def destroy? = admin_or_member?

  private

  def admin_or_member? = staff?(:write) || member?
  def membership_event = record&.event

end
