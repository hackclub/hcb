# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261215120000_merge_repayment_allocations_into_repayments")

RSpec.describe MergeRepaymentAllocationsIntoRepayments do
  let(:connection) { ActiveRecord::Base.connection }

  around do |example|
    original_search_path = connection.schema_search_path
    connection.execute("CREATE SCHEMA repayment_merge_test")
    connection.schema_search_path = "repayment_merge_test"

    connection.create_table(:disbursements)
    connection.create_table(:ledger_items)
    connection.create_table(:repayments) do |t|
      t.references :disbursement, foreign_key: true, index: { unique: true }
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
      INSERT INTO disbursements (id) VALUES (11), (12);
      INSERT INTO ledger_items (id) VALUES (21), (22);
      INSERT INTO repayments (id, disbursement_id, created_at, updated_at) VALUES (31, 11, '2026-01-01', '2026-01-02'), (32, 12, '2026-02-01', '2026-02-02');
    SQL

    example.run
  ensure
    connection.schema_search_path = original_search_path
    connection.execute("DROP SCHEMA IF EXISTS repayment_merge_test CASCADE")
    connection.schema_cache.clear!
  end

  it "moves each repayment's one allocation onto it, snapshots included, through rollback" do
    connection.execute <<~SQL
      INSERT INTO repayment_allocations (repayment_id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at)
      VALUES (31, 21, 10000, '{"CanonicalTransaction:1":{"slug":"food-fun","assignment_strategy":"automatic"}}', '2026-01-01', '2026-01-02'),
             (32, 21, 2345, '{}', '2026-02-01', '2026-02-02');
    SQL

    described_class.new.migrate(:up)

    expect(connection.table_exists?(:repayment_allocations)).to be(false)
    rows = connection.select_rows("SELECT id, ledger_item_id, amount_cents, previous_categories::text FROM repayments ORDER BY id")
    expect(rows).to eq([[31, 21, 10000, '{"CanonicalTransaction:1": {"slug": "food-fun", "assignment_strategy": "automatic"}}'], [32, 21, 2345, "{}"]])
    expect(connection.check_constraints(:repayments).map(&:name)).to include("repayments_positive_amount")

    described_class.new.migrate(:down)

    expect(connection.column_exists?(:repayments, :ledger_item_id)).to be(false)
    expect(connection.select_rows("SELECT repayment_id, ledger_item_id, amount_cents FROM repayment_allocations ORDER BY repayment_id")).to eq([[31, 21, 10000], [32, 21, 2345]])
  end

  it "refuses to run while a repayment repays more than one transaction" do
    connection.execute <<~SQL
      INSERT INTO repayment_allocations (repayment_id, ledger_item_id, amount_cents, created_at, updated_at)
      VALUES (31, 21, 100, now(), now()), (31, 22, 100, now(), now()), (32, 21, 100, now(), now());
    SQL

    expect { described_class.new.migrate(:up) }.to raise_error(/1 repayments don't repay exactly one transaction/)
    expect(connection.column_exists?(:repayments, :ledger_item_id)).to be(false)
  end
end
