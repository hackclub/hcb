# frozen_string_literal: true

class OrganizerPositionInvite::LinkPolicy < ApplicationPolicy
  def index? = admin_or_manager?
  def show? = true
  def create? = admin_or_manager?
  def deactivate? = admin_or_manager?

end
