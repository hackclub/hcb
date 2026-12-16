# frozen_string_literal: true

class PunditLegacy::GSuitePolicy < ::ApplicationPolicy
  def index?
    user.auditor?
  end

  def create?
    user.admin?
  end

  def show?
    user.auditor? || (OrganizerPosition.role_at_least?(user, record.event, :reader) && !record.revocation.present?)
  end

  def edit?
    user.admin?
  end

  def update?
    user.admin?
  end

  def destroy?
    user.admin?
  end

  def bulk_upload_accounts?
    user.admin? && record.verified? && !record.revocation&.revoked?
  end

end
