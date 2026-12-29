# frozen_string_literal: true

class CreateUserReceiptEmails < ActiveRecord::Migration[8.1]
  def change
    create_table :user_receipt_emails do |t|
      t.references :user, null: false, foreign_key: true
      t.string :email, null: false
      t.datetime :verified_at
      t.datetime :verification_sent_at
      t.text :verification_token_ciphertext
      t.string :verification_token_bidx
      t.timestamps
    end

    add_index :user_receipt_emails, [:user_id, :email], unique: true
    add_index :user_receipt_emails, :email,
              unique: true,
              where: "verified_at IS NOT NULL",
              name: "index_user_receipt_emails_on_verified_email"
    add_index :user_receipt_emails, :verification_token_bidx, unique: true
  end

end
