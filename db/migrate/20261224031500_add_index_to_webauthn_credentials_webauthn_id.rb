# frozen_string_literal: true

# Passkey sign-in looks a key up with `WebauthnCredential.find_by(webauthn_id:)`
# before it knows whose it is. The model only validates uniqueness from this
# release on, so this fails if older rows share a key ID. Check before deploying:
#   SELECT webauthn_id, count(*) FROM webauthn_credentials GROUP BY 1 HAVING count(*) > 1
class AddIndexToWebauthnCredentialsWebauthnId < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:webauthn_credentials, :webauthn_id, valid: false)
      remove_index :webauthn_credentials, :webauthn_id, algorithm: :concurrently
    end

    # LoginsController#passkey
    add_index :webauthn_credentials, :webauthn_id, unique: true, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :webauthn_credentials, :webauthn_id, algorithm: :concurrently, if_exists: true
  end

end
