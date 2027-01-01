# frozen_string_literal: true

class GSuitePolicy < ApplicationPolicy
  def index? = staff?(:read)
  def create? = staff?(:write)
  def show? = staff?(:read) || (reader? && !record.revocation.present?)
  # The workspace's page.
  def view_page? = staff?(:read) || (reader? && !record.revocation.present?)
  # The list of accounts on the org's Google Workspace page, and the domain
  # verification key in its DNS records.
  alias_rule :view_accounts?, :view_verification_key?, to: :auditor_or_reader?
  def edit? = staff?(:write)
  def update? = staff?(:write)
  def destroy? = staff?(:write)
  def bulk_upload_accounts? = staff?(:write) && record.verified? && !record.revocation&.revoked?

end
