# frozen_string_literal: true

class Reimbursement::ExpensePolicy < ApplicationPolicy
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

  # Who may attach receipts to this expense, through ReceiptablePolicy: the
  # report's submitter, who may not be in the organization, or its members.
  def receiptable_upload? = staff?(:write) || user_made_expense? || member?

  # Who may delete a receipt attached to this expense, through ReceiptPolicy:
  # the report's submitter, who may not be in the organization, or a manager.
  # Mileage and fee expenses have only ever let any member delete instead.
  def receipt_destroy?
    return member? unless record.instance_of?(Reimbursement::Expense)

    user_made_expense? || manager?
  end

  private

  # Admins hold every role, even on an expense with no org yet.
  def manager?(...) = staff?(:write) || super

  def creator? = record.report.user == user
  def unlocked? = !record.report.locked?

end
