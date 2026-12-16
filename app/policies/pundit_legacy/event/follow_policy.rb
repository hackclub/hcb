# frozen_string_literal: true

class PunditLegacy::Event::FollowPolicy < ::ApplicationPolicy
  def create?
    user == record.user
  end

  def destroy?
    user == record.user || OrganizerPosition.role_at_least?(user, record.event, :manager)
  end

end
