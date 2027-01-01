# frozen_string_literal: true

class AddApiFieldsToExports < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    # Exports from before this column were sent as soon as they were made
    add_column :exports, :status, :string, null: false, default: "completed"
    add_column :exports, :event_id, :bigint
    add_column :exports, :api_authorization_id, :bigint
    add_column :exports, :api_type, :string
    add_column :exports, :format, :string
    add_column :exports, :completed_at, :datetime
    add_column :exports, :failed_at, :datetime
    add_index :exports, [:requested_by_id, :created_at, :id], algorithm: :concurrently
  end

end
