# frozen_string_literal: true

class AddExtractedInvoiceNumberToReceipts < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :extracted_invoice_number, :string
  end

end
