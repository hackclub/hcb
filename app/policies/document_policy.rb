# frozen_string_literal: true

class DocumentPolicy < ApplicationPolicy
  # index?, fiscal_sponsorship_letter? and verification_letter? are asked
  # about the org; common_index? about the class, and create? too from the
  # upload buttons; the rest about a document.
  def common_index? = staff?(:read)
  def index? = staff?(:read) || reader?(record)
  def create? = staff?(:write)
  def show? = staff?(:read)
  # The page's download, edit, archive and destroy buttons. The page also
  # shows them to whoever uploaded the document.
  alias_rule :view_actions?, to: :auditor?
  # A common document's page, rather than its download.
  alias_rule :open_common_document_page?, to: :admin?
  def update? = staff?(:write)
  def destroy? = staff?(:write)

  # Signed-out visitors can't, even for a document with no org.
  def download? = user.present? && (staff?(:read) || record.event.nil? || reader?)

  def fiscal_sponsorship_letter? = letter?
  def verification_letter? = letter? && record.account_number.present?

  def ways_to_give?
    Flipper.enabled?(:ways_to_give_2026_12_16, record) &&
      record.approved? && !record.demo_mode? && !record.financially_frozen? &&
      record.plan.donations_enabled? &&
      (reader?(record) || staff?(:read))
  end

  # The PDF only shows the organization's bank details to people who can already see them in the app.
  def ways_to_give_bank_details? = ways_to_give? && record.account_number.present? && record.routing_number.present? && allowed_to?(:account_number?, record, with: EventPolicy)

  def toggle_archive? = staff?(:write)

  private

  def letter? = !(record&.unapproved? || record&.pending?) && !record.demo_mode? && (reader?(record) || staff?(:read))

end
