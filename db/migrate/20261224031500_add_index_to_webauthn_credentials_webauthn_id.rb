# frozen_string_literal: true

class AddIndexToWebauthnCredentialsWebauthnId < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :webauthn_credentials, :webauthn_id, unique: true, algorithm: :concurrently
  end

end
