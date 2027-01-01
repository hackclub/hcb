# frozen_string_literal: true

class CreateApiConfirmations < ActiveRecord::Migration[8.1]
  def change
    create_table :api_confirmations do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.references :api_authorization, null: false, foreign_key: true
      t.string :operation_id, null: false
      t.string :request_digest, null: false
      t.text :request_ciphertext, null: false
      t.string :summary, null: false
      t.bigint :event_id
      t.string :status, null: false
      t.datetime :expires_at, null: false, index: true
      t.datetime :approved_at
      t.datetime :denied_at
      t.datetime :consumed_at
      t.bigint :approved_session_id
      t.timestamps

      t.index [:user_id, :status]
      t.index [:api_authorization_id, :request_digest], unique: true, where: "status = 'pending'", name: "index_api_confirmations_on_pending_request"
    end
  end

end
