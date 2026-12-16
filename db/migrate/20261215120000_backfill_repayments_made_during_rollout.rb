# frozen_string_literal: true

# From this release on, repayments are read from their own columns, which
# BackfillRepaidLedgerItemOnRepayments filled in. Repayments the release before
# that made while both ran side by side were left blank, so this fills them in
# too.
#
# The columns stay nullable, and repayment_allocations stays, until no release
# writes a repayment before its allocation: a follow-up makes them required and
# drops the table.
class BackfillRepaymentsMadeDuringRollout < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    split = select_value(<<~SQL)
      SELECT COUNT(*) FROM repayments
      WHERE ledger_item_id IS NULL
        AND (SELECT COUNT(*) FROM repayment_allocations WHERE repayment_id = repayments.id) <> 1
    SQL
    if split.to_i.positive?
      raise "#{split} repayments don't repay exactly one transaction; split them into one repayment per transaction first"
    end

    # The tables are small, and one statement leaves no repayment half-copied.
    safety_assured do
      execute <<~SQL
        UPDATE repayments
        SET ledger_item_id = allocations.ledger_item_id,
            amount_cents = allocations.amount_cents,
            previous_categories = allocations.previous_categories
        FROM repayment_allocations allocations
        WHERE allocations.repayment_id = repayments.id
          AND repayments.ledger_item_id IS NULL
      SQL
    end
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
