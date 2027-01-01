# frozen_string_literal: true

class CreateApiAuthorizations < ActiveRecord::Migration[8.1]
  def change
    create_table :api_authorizations do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.references :application, foreign_key: { to_table: :oauth_applications }
      t.string :kind, null: false
      t.string :name
      t.text :scopes, null: false, default: ""
      t.boolean :all_organizations, null: false, default: true
      t.bigint :payment_limit_cents
      t.datetime :expires_at, index: true
      t.datetime :revoked_at
      t.datetime :last_used_at
      t.inet :created_from_ip
      t.string :token_last_four
      t.timestamps

      t.index [:user_id, :revoked_at]
      t.check_constraint "(application_id IS NULL) = (kind = 'personal_access_token')", name: "api_authorizations_application_matches_kind"
      t.check_constraint "payment_limit_cents > 0", name: "api_authorizations_payment_limit_positive"
    end
  end

end
