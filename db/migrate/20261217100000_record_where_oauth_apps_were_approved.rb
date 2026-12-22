# frozen_string_literal: true

# Remembers which browser session approved each OAuth grant, and which grant
# each token came from, so Security → Sessions can show where someone was
# when they connected an app instead of where the app's servers are.
class RecordWhereOauthAppsWereApproved < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :oauth_access_grants, :user_session, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :oauth_access_grants, :user_sessions, on_delete: :nullify, validate: false, if_not_exists: true
    validate_foreign_key :oauth_access_grants, :user_sessions

    add_reference :api_tokens, :access_grant, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :api_tokens, :oauth_access_grants, column: :access_grant_id, on_delete: :nullify, validate: false, if_not_exists: true
    validate_foreign_key :api_tokens, :oauth_access_grants, column: :access_grant_id
  end

  def down
    remove_reference :api_tokens, :access_grant, foreign_key: { to_table: :oauth_access_grants }, index: true
    remove_reference :oauth_access_grants, :user_session, foreign_key: true, index: true
  end

end
