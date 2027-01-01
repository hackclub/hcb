# frozen_string_literal: true

class CreateApiIdempotencyKeys < ActiveRecord::Migration[8.1]
  def change
    create_table :api_idempotency_keys do |t|
      t.references :api_authorization, null: false, foreign_key: true, index: false
      t.string :key, null: false, limit: 255
      t.string :operation_id, null: false
      t.string :request_fingerprint, null: false
      t.string :state, null: false
      t.datetime :locked_at, null: false
      t.integer :response_status
      t.text :response_body_ciphertext
      t.string :resource_type
      t.bigint :resource_id
      t.datetime :expires_at, null: false, index: true
      t.timestamps

      t.index [:api_authorization_id, :key], unique: true
    end
  end

end
