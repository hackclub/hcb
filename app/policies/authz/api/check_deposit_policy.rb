# frozen_string_literal: true

class Authz::Api::CheckDepositPolicy < Authz::ApplicationPolicy
  def show? = record.event.is_public?

end
