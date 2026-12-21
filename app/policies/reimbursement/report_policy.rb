# frozen_string_literal: true

class Reimbursement::ReportPolicy < ApplicationPolicy
  def new? = reader?

  def create?
    record.event.present? && !record.event.demo_mode && (record.event.public_reimbursement_page_available? || member?)
  end

  def bulk_create? = !record.event.demo_mode && manager?

  def show? = reader? || creator? || staff?(:read)
  alias_rule :wise_transfer_quote?, :wise_transfer_breakdown?, to: :show?

  # The reimbursee's payout methods, bank details included.
  def payout_methods? = staff?(:write) || creator?

  def edit? = manager? || (creator? && unlocked?)
  def update? = manager? || (creator? && open?)

  # Placing the report on `record.event`: changing an existing report's org
  # (ReportsController#update), or building one on the destination org when
  # moving an expense (ExpensesController#update). Callers set `record.event`
  # to the destination first.
  #
  # Card grant reports stay on the grant's org, which funds them; admins can't
  # bypass this.
  #
  # TODO: needs a manager because changing the org has side effects (expenses
  # reset to pending, stale approvals and reviewer). Members should be able to
  # once approvals the destination's managers wouldn't have given are cleared.
  #
  # The creator of a saved report with no org yet (email, SMS, Discord) may
  # place it on any org they could create a report on.
  def change_event?
    return false if record.card_grant_id.present?
    return true if manager?

    creator? && record.persisted? && record.event_id_in_database.nil? &&
      (record.event ? create? : record.event_id.nil?)
  end

  def submit? = unlocked? && (manager? || creator?)
  def draft? = ((manager? || creator?) && open?) || (manager? && record.rejected?)

  def request_reimbursement? = (staff?(:write) || (manager? && !creator?)) && open?
  alias_rule :approve?, to: :request_reimbursement?

  def convert_to_wise_transfer? = staff?(:write) && record.event.present? && !record.event.financially_frozen?

  def request_changes? = manager? && open?
  alias_rule :reject?, to: :request_changes?

  def update_currency? = (manager? || creator?) && open? && record.mismatched_currency?
  def update_payout_method? = (staff?(:write) || creator?) && record.can_change_payout_method?

  def admin_approve? = staff?(:write) && open?

  def admin_send_wise_transfer? = staff?(:write)
  alias_rule :retry?, :reverse?, to: :admin_send_wise_transfer?

  def destroy? = ((manager? || creator?) && record.draft?) || (staff?(:write) && !record.reimbursed?)

  # ReportsController#update drops maximum_amount unless this allows it.
  def set_maximum_amount? = manager? && details_editable?

  # ReportsController#update drops reviewer_id unless this or
  # #set_own_reviewer? allows it.
  def set_reviewer? = manager?

  # Card grant recipients may pick their own reviewer.
  def set_own_reviewer? = creator? && record.reviewer_assignable_by_creator? && details_editable?

  # Managers review reports: they get the report's actions, as its creator
  # does, and its review requests, and submit without picking a reviewer.
  alias_rule :review_report?, :skip_choosing_reviewer?, to: :admin_or_manager?

  # The HCB team's controls on a report, even their own: reject, return it to
  # its creator, and approve it once the org has.
  alias_rule :use_hcb_review_controls?, to: :admin?

  # Moving a report to any org, or its expenses to the person's reports in
  # any org.
  alias_rule :move_to_any_org?, :move_expenses_to_any_org?, to: :admin?

  # Changing the cap on one's own report once it's no longer a draft.
  alias_rule :change_own_maximum_amount?, to: :admin?

  # Members see the delete and settings buttons, disabled when they can't use
  # them.
  alias_rule :view_destroy_button?, :view_settings_button?, to: :admin_or_member?

  private

  # Admins hold every role, even on a report with no org yet.
  def manager?(...) = staff?(:write) || super
  def reader?(...) = staff?(:write) || super

  def creator? = record.user == user
  def open? = !record.closed?
  def unlocked? = !record.locked?
  def details_editable? = record.draft? || record.submitted?

end
