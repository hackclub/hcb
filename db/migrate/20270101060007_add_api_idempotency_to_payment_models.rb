# frozen_string_literal: true

class AddApiIdempotencyToPaymentModels < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[disbursements ach_transfers increase_checks wires wise_transfers check_deposits payments card_grants].freeze

  def change
    TABLES.each do |table|
      change_table table, bulk: true do |t|
        t.string :idempotency_key
        t.bigint :api_authorization_id
      end
      add_index table, [:api_authorization_id, :idempotency_key],
                unique: true, where: "idempotency_key IS NOT NULL",
                algorithm: :concurrently, name: "index_#{table}_on_api_idempotency"
    end
  end

end
