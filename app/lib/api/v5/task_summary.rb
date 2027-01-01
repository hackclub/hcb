# frozen_string_literal: true

module Api
  module V5
    # How many things are waiting on someone, in the organizations their token
    # covers. `within` is their IDs, or nil for all.
    module TaskSummary
      module_function

      def for(user, within:)
        key = [:task_summary, user.id, within]
        cache = (Current.user_visibility ||= {})
        cache[key] ||= {
          missing_receipt_count: Ledger::Item.missing_receipt_for(user, organization_ids: within).count,
          pending_invitation_count: limit(user.organizer_position_invites.pending, within).count,
          reimbursement_draft_count: limit(user.reimbursement_reports.draft, within).count,
          reimbursement_review_count: limit(Reimbursement::Report.to_review(user), within).count,
        }
      end

      def limit(relation, within) = within ? relation.where(event_id: within) : relation
    end
  end
end
