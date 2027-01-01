# frozen_string_literal: true

# Listing an organization's or a person's activities newest first sorts by
# creation time, then ID. With these indexes, Postgres reads a page of either in
# order instead of sorting everything the organization or person has.
class AddFeedIndexesToActivities < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEXES = {
    "index_activities_on_event_and_created_at" => [:event_id, :created_at, :id],
    "index_activities_on_owner_and_created_at" => [:owner_type, :owner_id, :created_at, :id],
  }.freeze

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    INDEXES.each do |name, columns|
      # A failed concurrent build leaves an invalid index behind, which
      # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
      if index_exists?(:activities, columns, name:, valid: false)
        remove_index :activities, name:, algorithm: :concurrently
      end

      # Strong Migrations advises against indexes of more than three columns. The
      # owner's takes two to identify the person, and the rest are the sort.
      safety_assured { add_index :activities, columns, name:, algorithm: :concurrently, if_not_exists: true }
    end
  end

  def down
    INDEXES.each_key do |name|
      remove_index :activities, name:, algorithm: :concurrently, if_exists: true
    end
  end

end
