# frozen_string_literal: true

class EventTagPolicy < ApplicationPolicy
  def create? = staff?(:write)
  def destroy? = staff?(:write)
  def toggle_event_tag? = staff?(:write)

end
