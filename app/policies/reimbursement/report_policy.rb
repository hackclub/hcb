# frozen_string_literal: true

module Reimbursement
  class ReportPolicy < ApplicationPolicy
    def new?
      admin || reader
    end

    def create?
      record.event.present? && !record.event.demo_mode && (record.event.public_reimbursement_page_available? || admin || OrganizerPosition.role_at_least?(user, record.event, :member))
    end

    def show?
      admin || reader || creator || auditor
    end

    def wise_transfer_quote?
      show?
    end

    def wise_transfer_breakdown?
      show?
    end

    # The reimbursee's payout methods, bank details included.
    def payout_methods?
      admin || creator
    end

    def edit?
      admin || manager || (creator && unlocked)
    end

    def update?
      admin || manager || (creator && open)
    end

    # Authorization for placing a report on `record.event` — either changing
    # the event of an existing report (ReportsController#update) or building
    # a fresh report on a destination event as part of moving an expense
    # (ExpensesController#update). Callers must ensure `record.event` has
    # been set to the destination event before authorizing (ActiveRecord
    # FK-cache reset on `event_id=` takes care of this for the reports
    # path).
    #
    # Card-grant-backed reports are locked to the grant's event: the grant's
    # funds are sourced from that event, and moving the report elsewhere
    # would decouple the funds from the grant. Admins cannot bypass this.
    #
    # TODO: currently requires manager because changing the event carries
    # cascade side-effects (expenses reset to pending, stale approved_by_id
    # on each expense, stale reviewer_id, etc.). The intended long-term
    # behavior is to allow members to change the event provided approvals
    # the destination event's managers wouldn't have granted are cleared.
    #
    # Exception: the creator of a still-eventless report (email, SMS, Discord)
    # may place it on any event they could `create?` a report on. `persisted?`
    # keeps the unsaved-report path in ExpensesController#update manager-only.
    def change_event?
      return false if record.card_grant_id.present?
      return true if admin || manager

      creator && record.persisted? && record.event_id_in_database.nil? &&
        (record.event ? create? : record.event_id.nil?)
    end

    def submit?
      unlocked && (admin || manager || creator)
    end

    def draft?
      ((admin || manager || creator) && open) || ((admin || manager) && record.rejected?)
    end

    def request_reimbursement?
      (admin || (manager && !creator)) && open
    end

    def convert_to_wise_transfer?
      admin && record.event.present? && !record.event.financially_frozen?
    end

    def request_changes?
      (admin || manager) && open
    end

    def approve?
      (admin || (manager && !creator)) && open
    end

    def reject?
      (admin || manager) && open
    end

    def update_currency?
      (admin || manager || creator) && open && record.mismatched_currency?
    end

    def update_payout_method?
      (admin || creator) && record.can_change_payout_method?
    end

    def admin_approve?
      admin && open
    end

    def admin_send_wise_transfer?
      admin
    end

    def retry?
      admin
    end

    def reverse?
      admin
    end

    def destroy?
      ((manager || creator) && record.draft?) || (admin && !record.reimbursed?)
    end

    # ReportsController#update drops maximum_amount unless this allows it.
    def set_maximum_amount?
      (admin || manager) && details_editable
    end

    # ReportsController#update drops reviewer_id unless this or
    # #set_own_reviewer? allows it.
    def set_reviewer?
      admin || manager
    end

    # Card grant recipients may pick their own reviewer.
    def set_own_reviewer?
      creator && record.reviewer_assignable_by_creator? && details_editable
    end

    private

    def admin
      user&.admin?
    end

    def auditor
      user&.auditor?
    end

    def manager
      record.event && OrganizerPosition.role_at_least?(user, record.event, :manager)
    end

    def reader
      record.event && OrganizerPosition.role_at_least?(user, record.event, :reader)
    end

    def creator
      record.user == user
    end

    def open
      !record.closed?
    end

    def unlocked
      !record.locked?
    end

    def details_editable
      record.draft? || record.submitted?
    end

  end
end
