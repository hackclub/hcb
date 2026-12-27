# frozen_string_literal: true

class EmburseTransactionPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read) || reader?
  alias_rule :view_receipts?, to: :auditor_or_reader?
  def edit? = staff?(:write)
  def update? = staff?(:write)

end
