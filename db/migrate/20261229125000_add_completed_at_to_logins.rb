# frozen_string_literal: true

class AddCompletedAtToLogins < ActiveRecord::Migration[8.1]
  def change
    add_column :logins, :completed_at, :datetime
  end

end
