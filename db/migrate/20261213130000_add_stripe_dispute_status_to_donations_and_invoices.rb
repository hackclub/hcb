# frozen_string_literal: true

class AddStripeDisputeStatusToDonationsAndInvoices < ActiveRecord::Migration[8.1]
  def change
    add_column :donations, :stripe_dispute_status, :string
    add_column :invoices, :stripe_dispute_status, :string
  end

end
