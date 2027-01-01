# frozen_string_literal: true

class ValidateApiAuthorizationForeignKeys < ActiveRecord::Migration[8.1]
  def up
    %i[api_tokens oauth_access_grants oauth_device_grants].each do |table|
      validate_foreign_key table, :api_authorizations
    end
  end

  def down = nil

end
