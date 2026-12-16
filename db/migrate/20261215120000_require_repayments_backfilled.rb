# frozen_string_literal: true

# From this release on, repayments are read from their own columns. The
# previous release added them and keeps them in step;
# Maintenance::BackfillRepaymentRepaidLedgerItemsTask, run once it was fully
# deployed, filled in the repayments made before. This stops the deploy if
# any are still blank, which this release would read as repaying nothing.
#
# The columns stay nullable, and repayment_allocations stays, until no release
# writes a repayment before its allocation: a follow-up makes them required and
# drops the table.
class RequireRepaymentsBackfilled < ActiveRecord::Migration[8.1]
  def up
    blank = select_value("SELECT COUNT(*) FROM repayments WHERE ledger_item_id IS NULL").to_i
    return unless blank.positive?

    raise "#{blank} repayments have no repaid transaction yet; run Maintenance::BackfillRepaymentRepaidLedgerItemsTask on the previous release first"
  end

  # The previous release reads repayment_allocations, and repayments this one
  # made have none.
  def down
    safety_assured do
      execute <<~SQL
        INSERT INTO repayment_allocations (repayment_id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at)
        SELECT id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at FROM repayments
        WHERE ledger_item_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM repayment_allocations WHERE repayment_id = repayments.id)
      SQL
    end
  end

end
