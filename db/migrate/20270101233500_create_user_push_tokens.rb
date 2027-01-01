# frozen_string_literal: true

class CreateUserPushTokens < ActiveRecord::Migration[8.1]
  def change
    create_table :user_push_tokens do |t|
      t.references :user, null: false, foreign_key: true
      t.references :application, foreign_key: { to_table: :oauth_applications, on_delete: :cascade }
      t.text :token_ciphertext, null: false
      t.string :token_bidx, null: false, index: { unique: true }

      t.timestamps
    end
  end

end
