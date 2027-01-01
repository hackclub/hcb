# frozen_string_literal: true

class CreateDonationFields < ActiveRecord::Migration[8.1]
  def change
    create_table :donation_fields do |t|
      t.references :event, null: false, foreign_key: true
      t.string :label, null: false
      t.jsonb :options, null: false, default: []
      t.boolean :required, null: false, default: false

      t.datetime :deleted_at
      t.timestamps
    end
  end

end
