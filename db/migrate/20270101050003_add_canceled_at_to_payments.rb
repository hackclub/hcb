# frozen_string_literal: true

class AddCanceledAtToPayments < ActiveRecord::Migration[8.1]
  def change
    add_column :payments, :canceled_at, :datetime
  end

end
