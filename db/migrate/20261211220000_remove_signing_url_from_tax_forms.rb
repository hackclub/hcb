# frozen_string_literal: true

class RemoveSigningUrlFromTaxForms < ActiveRecord::Migration[8.1]
  def change
    safety_assured do
      remove_column :tax_forms, :signing_url, :string
    end
  end

end
