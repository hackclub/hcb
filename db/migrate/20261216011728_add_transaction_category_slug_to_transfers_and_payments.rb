# frozen_string_literal: true

class AddTransactionCategorySlugToTransfersAndPayments < ActiveRecord::Migration[8.1]
  def change
    add_column :ach_transfers, :transaction_category_slug, :string
    add_column :increase_checks, :transaction_category_slug, :string
    add_column :wires, :transaction_category_slug, :string
    add_column :wise_transfers, :transaction_category_slug, :string
    add_column :payments, :transaction_category_slug, :string
  end

end
