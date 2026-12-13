# frozen_string_literal: true

class AddAllowColumnsToCardGrantSettings < ActiveRecord::Migration[8.1]
  # rubocop:disable Rails/BulkChangeTable -- strong_migrations cannot inspect change_table
  def change
    add_column :card_grant_settings, :allow_stripe_card, :boolean, default: true, null: false
    add_column :card_grant_settings, :allow_reimbursement_report, :boolean, default: false, null: false
  end
  # rubocop:enable Rails/BulkChangeTable

end
