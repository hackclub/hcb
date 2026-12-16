# frozen_string_literal: true

class PunditLegacy::OrganizerPosition::Spending::Control::AllowancePolicy < ::ApplicationPolicy
  def new?
    create?
  end

  def create?
    user.admin? ||
      OrganizerPosition.role_at_least?(user, record.event, :manager)
  end

end
