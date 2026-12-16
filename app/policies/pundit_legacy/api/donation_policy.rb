# frozen_string_literal: true

class PunditLegacy::Api::DonationPolicy < ::Api::ApplicationPolicy
  def show?
    !record.pending? && record.event.is_public?
  end

end
