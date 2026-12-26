# frozen_string_literal: true

module AdminMcp
  class SubmissionPolicy < ApplicationPolicy
    def index? = user.present?
    def show? = owner? || staff?(:read) || approve?
    # Whoever could do every action in it themselves (A3).
    def approve? = user.present? && AdminMcp::Runner.can_decide?(record, user)
    def reject? = owner? || approve?

    private

    def owner? = user.present? && record.user.id == user.id

  end
end
