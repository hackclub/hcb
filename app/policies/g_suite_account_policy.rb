# frozen_string_literal: true

class GSuiteAccountPolicy < ApplicationPolicy
  # The record is a GSuite where callers create an account on it.
  def index? = staff?(:read)
  def create? = admin_or_unrevoked_manager?
  def show? = staff?(:read) || (reader? && !record.g_suite.revocation.present?)
  def reset_password? = admin_or_unrevoked_manager?
  def edit? = staff?(:write)
  def update? = staff?(:write)
  def destroy? = admin_or_unrevoked_manager?
  def reject? = staff?(:write)
  def toggle_suspension? = admin_or_unrevoked_manager?
  def unmanage? = staff?(:write) && Flipper.enabled?(:unmanage_gsuite_account, user)
  # A person's own information, so not auditor_or_reader?. Staff, or
  # whoever the account's backup email belongs to.
  def view_backup_email? = staff?(:read) || record.backup_email == user&.email

  private

  def admin_or_unrevoked_manager?
    return true if staff?(:write)

    revocation = record.is_a?(GSuite) ? record.revocation : record&.g_suite&.revocation
    manager? && !revocation&.revoked?
  end

end
