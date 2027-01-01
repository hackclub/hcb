# frozen_string_literal: true

class OrganizerPositionInvite::LinkPolicy < ApplicationPolicy
  # You need the token to open a link, so whoever can see a link already has it.
  public_field :public_token

  def index? = admin_or_manager?
  def show? = true
  def create? = admin_or_manager?
  def deactivate? = admin_or_manager?

end
