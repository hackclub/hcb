# frozen_string_literal: true

class AddV5FlagsToOauthApplications < ActiveRecord::Migration[8.1]
  def change
    change_table :oauth_applications, bulk: true do |t|
      t.boolean :first_party, null: false, default: false
      t.integer :api_version, null: false, default: 4
    end
  end

end
