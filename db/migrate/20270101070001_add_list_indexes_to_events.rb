# frozen_string_literal: true

class AddListIndexesToEvents < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :events, [:created_at, :id], algorithm: :concurrently
    add_index :events, [:parent_id, :created_at, :id], algorithm: :concurrently
  end

end
