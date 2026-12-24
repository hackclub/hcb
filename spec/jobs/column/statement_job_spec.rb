# frozen_string_literal: true

require "rails_helper"

RSpec.describe Column::StatementJob do
  def transaction(id, available_amount:, available_balance:)
    {
      "transaction_id"    => id,
      "effective_at"      => "2026-11-10T12:00:00Z",
      "effective_at_utc"  => "2026-11-10T17:00:00Z",
      "available_amount"  => available_amount,
      "available_balance" => available_balance,
      "bank_account_id"   => "bacc_123"
    }
  end

  before do
    allow(ColumnService).to receive(:transactions).and_return(
      "report" => [
        transaction("book_1", available_amount: -2_500, available_balance: -1_500),
        transaction("acht_1", available_amount: 1_000, available_balance: 1_000)
      ]
    )
    allow(ColumnService).to receive(:ach_transfer).with("acht_1").and_return(
      "company_name" => "=HYPERLINK(A1)", "company_entry_description" => "PAYMENT"
    )
    allow(ColumnService).to receive(:get).with("/transfers/book/book_1").and_return("description" => "Sweep to FS Main")
    allow(ColumnService).to receive(:balance_over_time).and_return({ starting: 0, closing: -1_500 })
  end

  it "neutralises formulas in descriptions and leaves the other columns unchanged" do
    described_class.perform_now(DateTime.new(2026, 11, 15))

    rows = CSV.parse(Column::Statement.last.file.download)

    expect(rows).to eq(
      [
        ["Date Posted", "Description", "Amount Cents", "Bank Account Id", "Available Balance", "Check Number"],
        ["2026-11-10T17:00:00Z", "'=HYPERLINK(A1) PAYMENT", "1000", "bacc_123", "1000", nil],
        ["2026-11-10T17:00:00Z", "Sweep to FS Main", "-2500", "bacc_123", "-1500", nil]
      ]
    )
  end

  it "neutralises a formula in the entry description when there's no company name" do
    allow(ColumnService).to receive(:ach_transfer).with("acht_1").and_return(
      "company_name" => "", "company_entry_description" => "=1+1"
    )

    described_class.perform_now(DateTime.new(2026, 11, 15))

    rows = CSV.parse(Column::Statement.last.file.download, headers: true)
    expect(rows["Description"]).to eq(["'=1+1", "Sweep to FS Main"])
  end
end
