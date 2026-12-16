# frozen_string_literal: true

class PunditLegacy::EmburseTransactionPolicy < ::ApplicationPolicy
  def index?
    user&.auditor?
  end

  def show?
    user&.auditor? || OrganizerPosition.role_at_least?(user, record.event, :reader)
  end

  def edit?
    user&.admin?
  end

  def update?
    user&.admin?
  end

end
