# frozen_string_literal: true

require "rails_helper"

RSpec.describe RawPendingColumnTransaction, type: :model do
  describe "#create_canonical_pending_transaction" do
    it "categorizes a Gusto transaction" do
      event = create(:event)
      allow(ColumnService).to receive(:post).and_return({ "id" => "acno_gusto", "account_number" => "1234", "routing_number" => "1234", "bic" => "1234" })
      event.create_column_account_number!

      raw_pending_column_transaction = described_class.create!(
        column_id: "acht_gusto",
        amount_cents: -100,
        date_posted: Date.current,
        column_transaction: { "account_number_id" => "acno_gusto", "company_name" => "GUSTO", "company_entry_description" => "FEE 123456" },
        column_event_type: "ach.incoming_transfer.settled",
      )

      expect(raw_pending_column_transaction.canonical_pending_transaction.category.slug).to eq("other-fees")
    end
  end
end
