# frozen_string_literal: true

class DocumentPolicy < ApplicationPolicy
  def common_index?
    user.auditor?
  end

  def index?
    # `record` in this context is an Event
    user.auditor? || OrganizerPosition.role_at_least?(user, record, :reader)
  end

  def new?
    user.admin?
  end

  def create?
    user.admin?
  end

  def show?
    user.auditor?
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

  def download?
    user.auditor? || record.event.nil? || OrganizerPosition.role_at_least?(user, record.event, :reader)
  end

  def fiscal_sponsorship_letter?
    !(record&.unapproved? || record&.pending?) && !record.demo_mode? && (OrganizerPosition.role_at_least?(user, record, :reader) || user.auditor?)
  end

  def verification_letter?
    !(record&.unapproved? || record&.pending?) && !record.demo_mode? && (OrganizerPosition.role_at_least?(user, record, :reader) || user.auditor?) && record.account_number.present?
  end

  def ways_to_give?
    Flipper.enabled?(:ways_to_give_2026_12_16, record) &&
      !(record&.unapproved? || record&.pending?) && !record.demo_mode? && !record.financially_frozen? &&
      record.plan.donations_enabled? &&
      (OrganizerPosition.role_at_least?(user, record, :reader) || user.auditor?)
  end

  # The PDF only shows the organization's bank details to people who can already see them in the app.
  def ways_to_give_bank_details?
    ways_to_give? && record.account_number.present? && EventPolicy.new(user, record).account_number?
  end

  def toggle_archive?
    user.admin?
  end

end
