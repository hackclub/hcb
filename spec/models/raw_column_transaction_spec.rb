# frozen_string_literal: true

require "rails_helper"

RSpec.describe RawColumnTransaction, type: :model do
  describe "#canonize" do
    def import(transaction_id)
      described_class.create!(
        amount_cents: -100,
        date_posted: Date.current,
        column_transaction: { "transaction_id" => transaction_id },
      ).canonical_transaction
    end

    before do
      allow(ColumnService).to receive(:ach_transfer).and_return({ "company_name" => "GUSTO", "company_entry_description" => "NET 123456" })
    end

    it "categorizes a Gusto transaction" do
      expect(import("acht_gusto").category.slug).to eq("payroll-payroll-taxes")
    end
  end

  describe "#remote_object" do
    subject(:raw_column_transaction) { described_class.new(column_transaction: { "transaction_id" => transaction_id }) }

    let(:transaction_id) { "acht_123" }
    let(:transfer) { { "company_name" => "Hack Club", "description" => "Donation" } }

    it "fetches the transfer from Column once per instance" do
      expect(ColumnService).to receive(:get).with("/transfers/ach/acht_123").once.and_return(transfer)

      expect(raw_column_transaction.remote_object).to eq(transfer)
      expect(raw_column_transaction.remote_object).to eq(transfer)
    end

    it "returns nil when the lookup fails, without retrying on the same instance" do
      expect(ColumnService).to receive(:get).with("/transfers/ach/acht_123").once.and_raise(Faraday::ServerError)

      expect(raw_column_transaction.remote_object).to be_nil
      expect(raw_column_transaction.remote_object).to be_nil
    end

    {
      "book_1" => "/transfers/book/book_1",
      "wire_1" => "/transfers/wire/wire_1",
      "swft_1" => "/transfers/international-wire/swft_1",
      "rttr_1" => "/transfers/realtime/rttr_1",
    }.each do |id, path|
      context "with transaction #{id}" do
        let(:transaction_id) { id }

        it "fetches #{path}" do
          expect(ColumnService).to receive(:get).with(path).and_return(transfer)

          expect(raw_column_transaction.remote_object).to eq(transfer)
        end
      end
    end

    context "with an unsupported transaction type" do
      let(:transaction_id) { "ipay_1" }

      it "returns nil without calling Column" do
        expect(ColumnService).not_to receive(:get)

        expect(raw_column_transaction.remote_object).to be_nil
      end
    end
  end
end
