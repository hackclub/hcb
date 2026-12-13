# frozen_string_literal: true

module Maintenance
  # Grants converted to reimbursement reports were previously stored as
  # `canceled` with an attached reimbursement report. They now have a dedicated
  # `converted_to_reimbursement` status; run this task after deploy to move
  # historical rows onto it without breaking rolling deploys.
  class BackfillConvertedCardGrantStatusTask < MaintenanceTasks::Task
    def collection
      CardGrant.canceled
               .where(id: Reimbursement::Report.with_deleted.where.not(card_grant_id: nil).select(:card_grant_id))
    end

    def process(card_grant)
      card_grant.update_column(:status, CardGrant.statuses[:converted_to_reimbursement])
    end

  end
end
