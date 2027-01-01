# frozen_string_literal: true

class AddShippingStatusToStripeCards < ActiveRecord::Migration[8.1]
  def change
    # Strong Migrations can't look inside `change_table`. Adding nullable
    # columns with no default doesn't rewrite the table.
    safety_assured do
      change_table :stripe_cards, bulk: true do |t|
        t.string :stripe_shipping_status
        t.datetime :stripe_shipping_eta
        t.string :stripe_shipping_carrier
        t.string :stripe_shipping_tracking_number
      end
    end
  end

end
