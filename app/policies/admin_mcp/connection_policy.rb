# frozen_string_literal: true

module AdminMcp
  # Agents belong to whoever connected them. Other staff can see what an agent
  # did, and admins can stop one, but only its own person can change its settings.
  class ConnectionPolicy < ApplicationPolicy
    def index? = user.present? && user.auditor?(override_pretend: true) || AdminMcp::Connection.exists?(user_id: user&.id)
    def create? = user.present? && user.auditor?(override_pretend: true)
    def show? = owner? || staff?(:read)
    def update? = owner?
    def disconnect? = owner? || staff?(:write)

    private

    def owner? = user.present? && record.user_id == user.id

  end
end
