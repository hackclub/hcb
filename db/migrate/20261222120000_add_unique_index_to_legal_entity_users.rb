# frozen_string_literal: true

class AddUniqueIndexToLegalEntityUsers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = "index_legal_entity_users_on_legal_entity_id_and_user_id"

  def up
    # A concurrent build that hits a duplicate leaves an invalid index behind,
    # so stop before starting one.
    duplicates = select_value(<<~SQL).to_i
      SELECT COUNT(*) FROM (
        SELECT 1 FROM legal_entity_users GROUP BY legal_entity_id, user_id HAVING COUNT(*) > 1
      ) duplicated_pairs
    SQL
    raise "#{duplicates} legal entity/user pair(s) are linked more than once. Remove the extra legal_entity_users rows, then run this again." if duplicates > 0

    # A user is linked to a legal entity at most once.
    add_index :legal_entity_users, [:legal_entity_id, :user_id], unique: true, name: INDEX_NAME, algorithm: :concurrently
  end

  def down
    remove_index :legal_entity_users, name: INDEX_NAME, algorithm: :concurrently, if_exists: true
  end

end
