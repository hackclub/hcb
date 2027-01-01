# frozen_string_literal: true

class Event::ScopedTagPolicy < ApplicationPolicy
  # A parent organization's own tags for its sub-organizations
  def api_show? = reader? || record.parent_event.publicly_visible?

  def create? = admin_or_manager?
  def update? = admin_or_manager?
  def destroy? = admin_or_manager?
  def toggle_tag? = admin_or_manager?

  private

  # Scoped tags belong to the parent org.
  def membership_event = record.parent_event

end
