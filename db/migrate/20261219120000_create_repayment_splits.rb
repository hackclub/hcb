# frozen_string_literal: true

class CreateRepaymentSplits < ActiveRecord::Migration[8.1]
  def change
    create_table :repayment_splits do |t|
      t.references :original_disbursement, null: false, foreign_key: { to_table: :disbursements }, index: false
      t.references :requested_by, foreign_key: { to_table: :users }
      t.datetime :canceled_at
      t.timestamps
    end

    # A transfer is undone and split at most once, unless that was canceled.
    # Lookups by original transfer are all for active splits, so this serves
    # them too.
    add_index :repayment_splits, :original_disbursement_id, unique: true, where: "canceled_at IS NULL", name: "index_repayment_splits_on_original_disbursement_id_active"
  end

end
