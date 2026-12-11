# frozen_string_literal: true

class AddRecipientCompanyToIncreaseChecks < ActiveRecord::Migration[8.1]
  def change
    add_column :increase_checks, :recipient_company, :string
  end

end
