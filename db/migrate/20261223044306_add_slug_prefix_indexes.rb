# frozen_string_literal: true

# `slug_candidates` on User and OrganizerPositionInvite counts the slugs that
# start with the new one (`slug LIKE 'name-%'`). Unless the collation is C, the
# unique indexes can't serve a prefix match, so each count reads every slug.
class AddSlugPrefixIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:users, name: "index_users_on_slug_pattern_ops", valid: false)
      remove_index :users, name: "index_users_on_slug_pattern_ops", algorithm: :concurrently
    end

    # User#slug_candidates, when friendly_id generates a user's slug
    add_index :users, :slug, opclass: :varchar_pattern_ops,
              name: "index_users_on_slug_pattern_ops",
              algorithm: :concurrently, if_not_exists: true

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:organizer_position_invites, name: "index_organizer_position_invites_on_slug_pattern_ops", valid: false)
      remove_index :organizer_position_invites, name: "index_organizer_position_invites_on_slug_pattern_ops", algorithm: :concurrently
    end

    # OrganizerPositionInvite#slug_candidates, when friendly_id generates an invite's slug
    add_index :organizer_position_invites, :slug, opclass: :varchar_pattern_ops,
              name: "index_organizer_position_invites_on_slug_pattern_ops",
              algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :users, name: "index_users_on_slug_pattern_ops", algorithm: :concurrently, if_exists: true
    remove_index :organizer_position_invites, name: "index_organizer_position_invites_on_slug_pattern_ops", algorithm: :concurrently, if_exists: true
  end

end
