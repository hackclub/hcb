# frozen_string_literal: true

class AddCategoryToLedgerItems < ActiveRecord::Migration[8.1]
  # rubocop:disable Rails/BulkChangeTable
  def change
    add_column :ledger_items, :category, :string
    add_column :ledger_items, :category_assignment_strategy, :string, null: false, default: "automatic"
  end
  # rubocop:enable Rails/BulkChangeTable

end
