# frozen_string_literal: true

class Authz::Api::InvoicePolicy < Authz::ApplicationPolicy
  # index? and create? are asked about the org; the rest about an invoice.
  def index? = reader?(record)
  def show? = record.event.is_public || reader?
  def create? = !record.unapproved? && record.plan.invoices_enabled? && member?(record)
  def unapproved? = record&.sponsor&.event&.unapproved?

end
