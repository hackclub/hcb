# frozen_string_literal: true

class AddListIndexToTags < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :tags, [:event_id, :created_at, :id], algorithm: :concurrently
  end

end
