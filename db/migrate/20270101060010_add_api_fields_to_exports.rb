# frozen_string_literal: true

class AddApiFieldsToExports < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    change_table :exports, bulk: true do |t|
      # Exports from before this column were sent as soon as they were made
      t.string :status, null: false, default: "completed"
      t.bigint :event_id
      t.bigint :api_authorization_id
      t.string :api_type
      t.string :format
      t.datetime :completed_at
      t.datetime :failed_at
    end
    add_index :exports, [:requested_by_id, :created_at, :id], algorithm: :concurrently
  end

end
