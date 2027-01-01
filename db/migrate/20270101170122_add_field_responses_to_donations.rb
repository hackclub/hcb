# frozen_string_literal: true

class AddFieldResponsesToDonations < ActiveRecord::Migration[8.1]
  def change
    # Nullable and without a default, so neither table is rewritten
    add_column :donations, :field_responses, :jsonb
    add_column :recurring_donations, :field_responses, :jsonb
  end

end
