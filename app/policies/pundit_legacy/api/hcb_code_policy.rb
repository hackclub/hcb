# frozen_string_literal: true

class PunditLegacy::Api::HcbCodePolicy < ::Api::ApplicationPolicy
  def show?
    record.events.any? { |event| event.is_public? }
  end

end
