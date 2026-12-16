# frozen_string_literal: true

# Copies each repayment's one allocation onto the repayment. From this release
# on, Repayment::Allocation keeps the copy in step. Repayments the previous
# release makes while both run side by side are left blank; the release that
# starts reading these columns backfills them again before making them
# required.
class BackfillRepaidLedgerItemOnRepayments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # Stops the deploy here rather than at the release that needs it.
    split = select_value(<<~SQL)
      SELECT COUNT(*) FROM repayments
      WHERE (SELECT COUNT(*) FROM repayment_allocations WHERE repayment_id = repayments.id) <> 1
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

  # The copy goes with the columns, in AddRepaidLedgerItemToRepayments#down.
  def down; end

end
