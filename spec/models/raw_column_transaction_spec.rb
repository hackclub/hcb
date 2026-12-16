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

    context "with a disbursement's book transfers" do
      let(:disbursement) do
        create(
          :disbursement,
          amount: 25_00,
          source_transaction_category: TransactionCategory.find_or_create_by!(slug: "donations"),
          destination_transaction_category: TransactionCategory.find_or_create_by!(slug: "food-fun"),
        )
      end
      let!(:outgoing_cpt) do
        rpodt = PendingTransactionEngine::RawPendingOutgoingDisbursementTransactionService::Disbursement::ImportSingle.new(disbursement:).run
        PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::OutgoingDisbursement.new(raw_pending_outgoing_disbursement_transaction: rpodt).run
      end
      let!(:incoming_cpt) do
        rpidt = PendingTransactionEngine::RawPendingIncomingDisbursementTransactionService::Disbursement::ImportSingle.new(disbursement:).run
        PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::IncomingDisbursement.new(raw_pending_incoming_disbursement_transaction: rpidt).run
      end

      def import_book_transfer(transaction_id, amount_cents:, memo:)
        allow(ColumnService).to receive(:get).with("/transfers/book/#{transaction_id}").and_return({ "description" => memo })

        described_class.create!(
          amount_cents:,
          date_posted: Date.current,
          column_transaction: { "transaction_id" => transaction_id },
        ).canonical_transaction
      end

      it "settles the outgoing transfer in the same database transaction, so the ledger item never counts it twice" do
        ledger_item = outgoing_cpt.ledger_item
        amounts = []
        allow_any_instance_of(Ledger::Item).to receive(:refresh!).and_wrap_original do |m, *args|
          m.call(*args).tap { amounts << m.receiver.amount_cents if m.receiver.id == ledger_item.id }
        end

        ct = import_book_transfer("book_outgoing", amount_cents: -25_00, memo: disbursement.outgoing_disbursement.short_code_memo)

        expect(ct.canonical_pending_transaction).to eq(outgoing_cpt)
        expect(ct.ledger_item).to eq(ledger_item)
        expect(ct.reload.category.slug).to eq("donations")
        expect(amounts).to be_present
        expect(amounts).to all(eq(-25_00))
      end

      it "settles the incoming transfer with the destination's category" do
        ct = import_book_transfer("book_incoming", amount_cents: 25_00, memo: disbursement.incoming_disbursement.short_code_memo)

        expect(ct.canonical_pending_transaction).to eq(incoming_cpt)
        expect(ct.reload.category.slug).to eq("food-fun")
      end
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
