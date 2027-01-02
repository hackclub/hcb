# frozen_string_literal: true

class CreateApiAuthorizationOrganizations < ActiveRecord::Migration[8.1]
  def change
    create_table :api_authorization_organizations do |t|
      t.references :api_authorization, null: false, foreign_key: true, index: false
      t.references :event, null: false, foreign_key: true
      t.timestamps

      t.index [:api_authorization_id, :event_id], unique: true, name: "index_api_authorization_organizations_uniquely"
    end
  end

end
