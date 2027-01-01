# frozen_string_literal: true

class CreateApiEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :api_events do |t|
      t.string :event_type, null: false
      t.string :resource_type, null: false
      t.string :resource_public_id, null: false
      t.string :subject_type, null: false
      t.bigint :subject_id, null: false
      t.bigint :event_id
      t.bigint :user_id
      t.string :audience, null: false, default: "readers"
      t.string :rule
      # Which transaction wrote the row, so the feed can wait for older ones
      t.bigint :xact_id, null: false, default: -> { "txid_current()" }
      t.datetime :created_at, null: false, index: true

      t.index [:xact_id, :id]
      t.index [:event_id, :xact_id, :id]
      t.index [:user_id, :xact_id, :id]
    end
  end

end
