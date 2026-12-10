# frozen_string_literal: true

module Maintenance
  # Disbursements created before transfer types existed have no transfer_type.
  # Marks them as plain transfers so the column can be made NOT NULL. Only the
  # column is set: their categories and transactions are left as they are.
  # Run once after deploying, and before the NOT NULL migration.
  class BackfillDisbursementTransferTypesTask < MaintenanceTasks::Task
    def collection
      Disbursement.where(transfer_type: nil)
    end

    def process(disbursement)
      disbursement.update_columns(transfer_type: "transfer")
    end

  end
end
