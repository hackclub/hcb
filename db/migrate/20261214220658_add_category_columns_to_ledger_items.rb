# frozen_string_literal: true

class AddCategoryColumnsToLedgerItems < ActiveRecord::Migration[8.1]
  # rubocop:disable Rails/BulkChangeTable
  def change
    add_column :ledger_items, :automatic_category, :string
    add_column :ledger_items, :manual_category, :string
    add_column :ledger_items, :category, :string
  end
  # rubocop:enable Rails/BulkChangeTable

end
