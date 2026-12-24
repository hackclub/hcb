# frozen_string_literal: true

class AddCardNameToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :card_name, :string
  end

end
