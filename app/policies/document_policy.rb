# frozen_string_literal: true

class DocumentPolicy < ApplicationPolicy
  # index?, fiscal_sponsorship_letter? and verification_letter? are asked
  # about the org; common_index? about the class, and create? too from the
  # upload buttons; the rest about a document.
  def common_index? = staff?(:read)
  def index? = staff?(:read) || reader?(record)
  def create? = staff?(:write)
  def show? = staff?(:read)
  # The document's page, rather than its download.
  def view_page? = staff?(:read)
  # The page's download, edit, archive and destroy buttons. The page also
  # shows them to whoever uploaded the document.
  alias_rule :view_actions?, to: :auditor?
  # A common document's page, rather than its download.
  alias_rule :open_common_document_page?, to: :admin?
  def update? = staff?(:write)
  def destroy? = staff?(:write)

  # Signed-out visitors can't, even for a common document. Ask common?, not
  # event.nil?: event is also nil when the document's org has been deleted.
  def download? = user.present? && (staff?(:read) || record.common? || reader?)

  def fiscal_sponsorship_letter? = letter?
  # The letter prints the org's full account and routing numbers.
  def verification_letter? = letter? && record.account_number.present? && allowed_to?(:account_number?, record, with: EventPolicy)
  def toggle_archive? = staff?(:write)

  private

  def letter? = !(record&.unapproved? || record&.pending?) && !record.demo_mode? && (reader?(record) || staff?(:read))

end
