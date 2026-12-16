# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261215120000_require_repayments_backfilled")

RSpec.describe RequireRepaymentsBackfilled do
  let(:connection) { ActiveRecord::Base.connection }

  around do |example|
    original_search_path = connection.schema_search_path
    connection.execute("CREATE SCHEMA repayment_backfill_test")
    connection.schema_search_path = "repayment_backfill_test"

    connection.create_table(:disbursements)
    connection.create_table(:ledger_items)
    connection.create_table(:repayments) do |t|
      t.references :disbursement, foreign_key: true, index: { unique: true }
      t.references :ledger_item, foreign_key: true
      t.integer :amount_cents
      t.jsonb :previous_categories, null: false, default: {}
      t.timestamps
    end
    connection.create_table(:repayment_allocations) do |t|
      t.references :repayment, null: false, foreign_key: true
      t.references :ledger_item, null: false, foreign_key: true
      t.integer :amount_cents, null: false
      t.jsonb :previous_categories, null: false, default: {}
      t.timestamps
    end
    connection.execute <<~SQL
      INSERT INTO disbursements (id) VALUES (11), (12), (13);
      INSERT INTO ledger_items (id) VALUES (21), (22);
    SQL

    example.run
  ensure
    connection.schema_search_path = original_search_path
    connection.execute("DROP SCHEMA IF EXISTS repayment_backfill_test CASCADE")
    connection.schema_cache.clear!
  end

  it "stops the deploy while a repayment hasn't been backfilled" do
    connection.execute <<~SQL
      INSERT INTO repayments (id, disbursement_id, ledger_item_id, amount_cents, created_at, updated_at)
      VALUES (31, 11, NULL, NULL, now(), now()), (32, 12, 22, 2345, now(), now());
    SQL

    expect { described_class.new.migrate(:up) }.to raise_error(/1 repayments have no repaid transaction yet/)
  end

  it "passes once every repayment is backfilled" do
    connection.execute <<~SQL
      INSERT INTO repayments (id, disbursement_id, ledger_item_id, amount_cents, created_at, updated_at)
      VALUES (32, 12, 22, 2345, now(), now());
    SQL

    expect { described_class.new.migrate(:up) }.not_to raise_error
  end

  it "gives repayments this release made an allocation when rolled back" do
    connection.execute <<~SQL
      INSERT INTO repayments (id, disbursement_id, ledger_item_id, amount_cents, created_at, updated_at)
      VALUES (31, 11, 21, 100, now(), now()), (33, 13, 22, 300, now(), now());
      INSERT INTO repayment_allocations (repayment_id, ledger_item_id, amount_cents, created_at, updated_at)
      VALUES (31, 21, 100, now(), now());
    SQL

    described_class.new.migrate(:down)

    expect(connection.select_rows("SELECT repayment_id, ledger_item_id, amount_cents FROM repayment_allocations ORDER BY repayment_id")).to eq([[31, 21, 100], [33, 22, 300]])
  end
end
