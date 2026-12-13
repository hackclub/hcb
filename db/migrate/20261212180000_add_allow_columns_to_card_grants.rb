# frozen_string_literal: true

class AddAllowColumnsToCardGrants < ActiveRecord::Migration[8.1]
  # rubocop:disable Rails/BulkChangeTable -- strong_migrations cannot inspect change_table
  def change
    # Nullable: NULL means "inherit the event's CardGrantSetting default", mirroring
    # how merchant/category locks fall back to the event-level setting.
    add_column :card_grants, :allow_stripe_card, :boolean
    add_column :card_grants, :allow_reimbursement_report, :boolean
  end
  # rubocop:enable Rails/BulkChangeTable

end
