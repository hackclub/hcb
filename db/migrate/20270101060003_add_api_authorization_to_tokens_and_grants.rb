# frozen_string_literal: true

class AddApiAuthorizationToTokensAndGrants < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[api_tokens oauth_access_grants oauth_device_grants].freeze

  def change
    TABLES.each do |table|
      add_reference table, :api_authorization, index: { algorithm: :concurrently }
      add_foreign_key table, :api_authorizations, validate: false
    end
  end

end
