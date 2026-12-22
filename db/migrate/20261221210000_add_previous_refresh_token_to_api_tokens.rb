# frozen_string_literal: true

# Doorkeeper changes how refreshing works when this column exists: the old
# token is revoked when the new one is first used, not when it is issued.
class AddPreviousRefreshTokenToApiTokens < ActiveRecord::Migration[8.1]
  def change
    add_column :api_tokens, :previous_refresh_token, :string, null: false, default: ""
  end

end
