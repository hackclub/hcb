# frozen_string_literal: true

class CreateChargeDisputes < ActiveRecord::Migration[8.1]
  def change
    create_table :charge_disputes do |t|
      t.string :stripe_dispute_id, null: false, index: { unique: true }
      # The donation or invoice whose payment was disputed
      t.references :disputable, polymorphic: true, null: false
      # HCB's reading of the dispute (see ChargeDispute.status_from), and
      # Stripe's own status it was read from
      t.string :status, null: false, index: true
      t.string :stripe_status, null: false
      t.string :reason, null: false
      t.bigint :amount_cents, null: false
      t.string :currency, null: false
      # Null once Stripe no longer takes evidence for the dispute
      t.datetime :evidence_due_by
      t.datetime :deadline_reminder_sent_at

      t.timestamps
    end
  end

end
