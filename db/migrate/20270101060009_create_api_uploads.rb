# frozen_string_literal: true

class CreateApiUploads < ActiveRecord::Migration[8.1]
  def change
    create_table :api_uploads do |t|
      t.references :api_authorization, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :status, null: false
      t.string :filename, null: false
      t.string :content_type, null: false
      t.bigint :byte_size, null: false
      t.string :sha256
      t.datetime :expires_at, null: false, index: true
      t.datetime :consumed_at
      t.timestamps

      t.check_constraint "byte_size > 0 AND byte_size <= 52428800", name: "api_uploads_byte_size_in_range"
    end
  end

end
