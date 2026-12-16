# frozen_string_literal: true

class PunditLegacy::Api::CheckDepositPolicy < ::Api::ApplicationPolicy
  def show?
    record.event.is_public?
  end

end
