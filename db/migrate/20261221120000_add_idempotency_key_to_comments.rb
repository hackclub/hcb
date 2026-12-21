# frozen_string_literal: true

class AddIdempotencyKeyToComments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :comments, :idempotency_key, :string
    add_index :comments, [:user_id, :idempotency_key], unique: true, where: "idempotency_key IS NOT NULL", algorithm: :concurrently
  end

end
