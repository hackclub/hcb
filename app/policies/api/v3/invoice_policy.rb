# frozen_string_literal: true

class Api::V3::InvoicePolicy < ApplicationPolicy
  # index? and create? are asked about the org; the rest about an invoice.
  def index? = reader?(record)
  def show? = record.event.publicly_visible? || reader?
  def create? = !record.unapproved? && record.plan.invoices_enabled? && member?(record)
  def unapproved? = record&.sponsor&.event&.unapproved?

end
