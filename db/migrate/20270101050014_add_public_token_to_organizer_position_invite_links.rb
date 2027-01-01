# frozen_string_literal: true

# Invite link URLs carry `public_token` instead of an ID derived from the
# numeric key. `legacy_url` marks the links that were already shared under the
# old URL, including any made while this deploys. The app turns it off for every
# link it creates from now on.
class AddPublicTokenToOrganizerPositionInviteLinks < ActiveRecord::Migration[8.1]
  def change
    # Neither column rewrites the table: one is nullable, the other has a
    # constant default.
    safety_assured do
      change_table :organizer_position_invite_links, bulk: true do |t|
        t.string :public_token
        t.boolean :legacy_url, default: true, null: false
      end
    end
  end

end
