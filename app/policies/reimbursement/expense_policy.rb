# frozen_string_literal: true

class Reimbursement::ExpensePolicy < ApplicationPolicy
  def show? = allowed_to?(:show?, record.report)

  def create? = unlocked? && (manager? || creator?)
  def update? = create? && !record.is_fee?
  alias_rule :destroy?, to: :update?

  # Moving an expense into any report by URL or ID, rather than one listed in
  # the "Move expense" form.
  def admin_move? = staff?(:write)

  def approve? = (staff?(:write) || (manager? && !creator?)) && record.report.submitted?
  alias_rule :unapprove?, to: :approve?

  # Guards the same nil == nil comparison as HcbCodePolicy#user_made_purchase?.
  def user_made_expense? = user.present? && record&.report&.user == user
  alias_rule :receiptable_upload?, to: :user_made_expense?

  private

  # Admins hold every role, even on an expense with no org yet.
  def manager?(...) = staff?(:write) || super

  def creator? = record.report.user == user
  def unlocked? = !record.report.locked?

end
