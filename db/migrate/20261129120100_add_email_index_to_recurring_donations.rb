# frozen_string_literal: true

class AddEmailIndexToRecurringDonations < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Users' recurring donations are looked up by email on every page that
  # renders the user nav.
  def change
    add_index :recurring_donations, :email, algorithm: :concurrently
  end

end
