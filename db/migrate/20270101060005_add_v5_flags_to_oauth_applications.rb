# frozen_string_literal: true

class AddV5FlagsToOauthApplications < ActiveRecord::Migration[8.1]
  # rubocop:disable Rails/BulkChangeTable -- strong_migrations can't check inside change_table
  def change
    # HCB's own apps. Only set by staff, in the console.
    add_column :oauth_applications, :first_party, :boolean, null: false, default: false
    # Which version of the API its tokens are for: 4 or 5
    add_column :oauth_applications, :api_version, :integer, null: false, default: 4
  end
  # rubocop:enable Rails/BulkChangeTable

end
