# frozen_string_literal: true

class AddSigningUrlCiphertextToTaxForms < ActiveRecord::Migration[8.1]
  def change
    add_column :tax_forms, :signing_url_ciphertext, :text
  end
end
