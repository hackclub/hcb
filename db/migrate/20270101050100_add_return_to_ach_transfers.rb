# frozen_string_literal: true

# A failed ACH transfer was either returned by the recipient's bank or canceled
# before it went out. Record which, and the bank's reason.
class AddReturnToAchTransfers < ActiveRecord::Migration[8.1]
  def change
    add_column :ach_transfers, :returned_at, :datetime
    add_column :ach_transfers, :return_reason, :text
  end

end
