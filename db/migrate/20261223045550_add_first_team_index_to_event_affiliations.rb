# frozen_string_literal: true

# The /first page finds the organization and the other users on someone's FIRST
# team by the league and team number in `metadata`. Without an index on those,
# it reads every organization's affiliations and, if none match, every user's.
class AddFirstTeamIndexToEventAffiliations < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:event_affiliations, name: "index_event_affiliations_on_league_and_team_number", valid: false)
      remove_index :event_affiliations, name: "index_event_affiliations_on_league_and_team_number", algorithm: :concurrently
    end

    # Event::Affiliation.matching_first_event_for and the teammate lookup in Users::FirstController
    add_index :event_affiliations,
              "(metadata ->> 'league'), (metadata ->> 'team_number')",
              name: "index_event_affiliations_on_league_and_team_number",
              algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :event_affiliations, name: "index_event_affiliations_on_league_and_team_number", algorithm: :concurrently, if_exists: true
  end

end
