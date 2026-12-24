# frozen_string_literal: true

class AddCodeDigestToLoginCodes < ActiveRecord::Migration[8.1]
  # Without a wrapping transaction, the lock from add_column is released
  # before the backfill instead of being held through it.
  disable_ddl_transaction!

  # Kept local so the migration doesn't depend on LoginCode, which ignores the
  # plaintext `code` column this reads.
  class MigrationLoginCode < ActiveRecord::Base
    self.table_name = "login_codes"

  end

  def up
    # Login codes are now stored as HMAC digests (see LoginCode.digest).
    # The plaintext `code` column is ignored by LoginCode and will be dropped
    # in a follow-up once this has deployed.
    add_column :login_codes, :code_digest, :text

    # Hash codes that can still be used, so people partway through signing in
    # when this deploys don't have to request a new one. 15 minutes matches
    # LoginCode::EXPIRATION.
    MigrationLoginCode.reset_column_information

    MigrationLoginCode
      .where(used_at: nil, code_digest: nil, created_at: 15.minutes.ago..)
      .where.not(code: nil)
      .find_each do |login_code|
        # Calls LoginCode.digest so the backfill can't drift from how codes are
        # verified. It's a pure function, unaffected by ignored_columns.
        login_code.update_columns(code_digest: LoginCode.digest(login_code.code, user_id: login_code.user_id))
      end
  end

  def down
    remove_column :login_codes, :code_digest
  end

end
