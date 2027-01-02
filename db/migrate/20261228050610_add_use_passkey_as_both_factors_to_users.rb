# frozen_string_literal: true

class AddUsePasskeyAsBothFactorsToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :use_passkey_as_both_factors, :boolean, null: false, default: false
  end

end
