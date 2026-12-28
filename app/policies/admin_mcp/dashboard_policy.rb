# frozen_string_literal: true

module AdminMcp
  # Only the person it was made for. Its queries quote what they asked about.
  class DashboardPolicy < ApplicationPolicy
    def index? = user.present?
    def show? = user.present? && record.user_id == user.id
    def destroy? = show?

  end
end
