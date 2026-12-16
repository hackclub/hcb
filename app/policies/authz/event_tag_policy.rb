# frozen_string_literal: true

class Authz::EventTagPolicy < Authz::ApplicationPolicy
  def create? = staff?(:write)
  def destroy? = staff?(:write)
  def toggle_event_tag? = staff?(:write)

end
