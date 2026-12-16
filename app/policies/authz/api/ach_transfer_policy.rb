# frozen_string_literal: true

class Authz::Api::AchTransferPolicy < Authz::ApplicationPolicy
  def show? = record.event.is_public?

end
