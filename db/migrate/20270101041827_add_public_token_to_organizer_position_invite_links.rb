# frozen_string_literal: true

# Invite link URLs carry `public_token` instead of an ID derived from the
# numeric key.
class AddPublicTokenToOrganizerPositionInviteLinks < ActiveRecord::Migration[8.1]
  def change
    add_column :organizer_position_invite_links, :public_token, :string
  end

end
