# frozen_string_literal: true

# A reversal is a separate ACH transfer at Column, so its Column id is kept
# here to recognize the pulled-back funds when they land.
class AddReversalColumnIdToAchTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :ach_transfers, :reversal_column_id, :text
    add_index :ach_transfers, :reversal_column_id, unique: true, algorithm: :concurrently
  end

end
