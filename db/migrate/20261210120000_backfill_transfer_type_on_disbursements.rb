# frozen_string_literal: true

# Transfers made before transfer types existed have no transfer_type. Mark them
# as plain transfers so the column can be made NOT NULL. Only the column is
# set: their categories and transactions stay as they are. Batched so that no
# single statement holds row locks for long.
class BackfillTransferTypeOnDisbursements < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  class Disbursement < ActiveRecord::Base
    self.table_name = "disbursements"

  end

  def up
    Disbursement.where(transfer_type: nil)
                .in_batches(of: 1_000) { |batch| batch.update_all(transfer_type: "transfer") }
  end

  def down
    # Irreversible: backfilled rows can't be told apart from real transfers.
  end

end
