# frozen_string_literal: true

class AddTrustedAsBothFactorsAtToWebauthnCredentials < ActiveRecord::Migration[8.1]
  def change
    add_column :webauthn_credentials, :trusted_as_both_factors_at, :datetime
  end

end
