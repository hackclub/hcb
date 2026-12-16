# frozen_string_literal: true

class Authz::Event::ScopedTagPolicy < Authz::ApplicationPolicy
  def create? = admin_or_manager?
  def update? = admin_or_manager?
  def destroy? = admin_or_manager?
  def toggle_tag? = admin_or_manager?

  private

  # Scoped tags belong to the parent org.
  def admin_or_manager? = staff?(:write) || manager?(record.parent_event)

end
