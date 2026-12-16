# frozen_string_literal: true

class Authz::DocumentPolicy < Authz::ApplicationPolicy
  # index?, fiscal_sponsorship_letter? and verification_letter? are asked
  # about the org; common_index? about the class; the rest about a document.
  def common_index? = staff?(:read)
  def index? = staff?(:read) || reader?(record)
  def create? = staff?(:write)
  def show? = staff?(:read)
  def update? = staff?(:write)
  def destroy? = staff?(:write)

  # Signed out, Pundit raised before reaching the document's org.
  def download? = user.present? && (staff?(:read) || record.event.nil? || reader?)

  def fiscal_sponsorship_letter? = letter?
  def verification_letter? = letter? && record.account_number.present?
  def toggle_archive? = staff?(:write)

  private

  def letter? = !(record&.unapproved? || record&.pending?) && !record.demo_mode? && (reader?(record) || staff?(:read))

end
