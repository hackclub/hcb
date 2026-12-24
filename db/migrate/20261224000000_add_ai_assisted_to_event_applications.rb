# frozen_string_literal: true

class AddAiAssistedToEventApplications < ActiveRecord::Migration[8.1]
  def change
    add_column :event_applications, :ai_assisted, :boolean, null: false, default: false
  end

end
