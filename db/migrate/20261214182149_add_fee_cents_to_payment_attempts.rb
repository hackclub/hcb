# frozen_string_literal: true

class AddFeeCentsToPaymentAttempts < ActiveRecord::Migration[8.1]
  def change
    add_column :payment_attempts, :fee_cents, :integer
  end

end
