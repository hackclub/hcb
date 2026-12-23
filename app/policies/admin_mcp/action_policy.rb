# frozen_string_literal: true

module AdminMcp
  class ActionPolicy < ApplicationPolicy
    def undo? = user.present? && AdminMcp::Runner.can_decide?(record.submission, user)

  end
end
