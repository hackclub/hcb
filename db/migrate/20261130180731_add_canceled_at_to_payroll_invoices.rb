# frozen_string_literal: true

class AddCanceledAtToPayrollInvoices < ActiveRecord::Migration[8.1]
  def change
    add_column :payroll_invoices, :canceled_at, :datetime
  end

end
