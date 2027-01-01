# frozen_string_literal: true

# Callers ask index? about an org's invoices, create? about the org, and the
# rest about an invoice.
class InvoicePolicy < ApplicationPolicy
  def index?
    return true if staff?(:read)

    event_ids = record.map(&:sponsor).map(&:event).pluck(:id)
    same_event = event_ids.uniq.size == 1 # a sanity check that all the invoices are on one org
    event = ::Event.find(event_ids.first)
    return false unless event.plan.invoices_enabled?
    return false if same_event && event.unapproved?

    same_event && reader?(event)
  end

  # Not public on transparent orgs: the form lists every sponsor's email and
  # address.
  def new? = !unapproved? && (staff?(:read) || reader?(record&.sponsor&.event))
  def create? = !record.unapproved? && record.plan.invoices_enabled? && member?(record)

  def show? = publicly_visible? || auditor_or_reader?
  def hosted? = auditor_or_reader?
  # The last four digits of the card the sponsor paid with.
  alias_rule :view_card_number?, to: :auditor_or_reader?
  def show_in_v4? = auditor_or_reader?

  def archive? = admin_or_manager?
  alias_rule :void?, :unarchive?, :manually_mark_as_paid?, to: :archive?

  def refund? = staff?(:write)

  # The org's managers are emailed about invoices sent by anyone who isn't
  # one. Asked as the invoice's creator.
  alias_rule :send_without_notifying_managers?, to: :admin_or_manager?

  # The sponsor's email and address, the card expiry, and the attachment
  # given when the invoice was marked as paid.
  alias_rule :view_sponsor_details?, to: :auditor_or_reader?

  private

  def membership_event = record.respond_to?(:event) ? record.event : record&.sponsor&.event
  def publicly_visible? = membership_event&.publicly_visible?
  def unapproved? = membership_event&.unapproved?

end
