# frozen_string_literal: true

class CreateNotificationSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :notification_settings do |t|
      t.references :user, null: false, foreign_key: true, index: false
      # NULL for someone's defaults; set for what they changed for one organization
      t.references :event, foreign_key: true
      # Only the notification types they changed, e.g. { "donation.received": "off" }
      t.jsonb :config, null: false, default: {}

      t.timestamps

      t.check_constraint "jsonb_typeof(config) = 'object'", name: "notification_settings_config_is_object"

      # One row of defaults per person, and one per organization. Two indexes,
      # because NULL event_ids never collide in a unique index.
      t.index :user_id, unique: true, where: "event_id IS NULL", name: "index_notification_settings_on_user_defaults"
      t.index [:user_id, :event_id], unique: true, where: "event_id IS NOT NULL", name: "index_notification_settings_on_user_and_event"
    end
  end

end
