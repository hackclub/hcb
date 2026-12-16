# frozen_string_literal: true

class Authz::OrganizerPositionInvite::LinkPolicy < Authz::ApplicationPolicy
  def index? = admin_or_manager?
  def show? = true
  def create? = admin_or_manager?
  def deactivate? = admin_or_manager?

  private

  def admin_or_manager? = staff?(:write) || manager?

end
