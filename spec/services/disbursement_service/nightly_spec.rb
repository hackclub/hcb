# frozen_string_literal: true

require "rails_helper"

RSpec.describe DisbursementService::Nightly do
  describe "#run" do
    context "with no pending disbursements" do
      it "returns early without making API calls" do
        expect(ColumnService).not_to receive(:post)

        described_class.new.run
      end
    end

    context "with a single pending disbursement" do
      let_it_be(:disbursement) { create(:disbursement, :pending, amount: 10000) }

      before do
        allow(ColumnService).to receive(:post)
      end

      it "creates two book transfers via ColumnService" do
        expect(ColumnService).to receive(:post).with(
          "/transfers/book",
          hash_including(
            idempotency_key: "#{disbursement.id}_outgoing",
            amount: 10000,
            currency_code: "USD",
            sender_bank_account_id: ColumnService::Accounts::FS_MAIN,
            receiver_bank_account_id: ColumnService::Accounts::FS_OPERATING
          )
        ).once

        expect(ColumnService).to receive(:post).with(
          "/transfers/book",
          hash_including(
            idempotency_key: "#{disbursement.id}_incoming",
            amount: 10000,
            currency_code: "USD",
            sender_bank_account_id: ColumnService::Accounts::FS_OPERATING,
            receiver_bank_account_id: ColumnService::Accounts::FS_MAIN
          )
        ).once

        described_class.new.run
      end

      it "uses the correct idempotency keys" do
        expect(ColumnService).to receive(:post).with(
          "/transfers/book",
          hash_including(idempotency_key: "#{disbursement.id}_outgoing")
        )
        expect(ColumnService).to receive(:post).with(
          "/transfers/book",
          hash_including(idempotency_key: "#{disbursement.id}_incoming")
        )

        described_class.new.run
      end

      it "uses the short code memo in the description" do
        expect(ColumnService).to receive(:post).with(
          "/transfers/book",
          hash_including(description: disbursement.outgoing_disbursement.short_code_memo)
        ).once

        expect(ColumnService).to receive(:post).with(
          "/transfers/book",
          hash_including(description: disbursement.incoming_disbursement.short_code_memo)
        ).once

        described_class.new.run
      end

      it "marks the disbursement as in_transit" do
        described_class.new.run

        expect(disbursement.reload).to be_in_transit
      end
    end

    context "with multiple pending disbursements" do
      let_it_be(:disbursement1) { create(:disbursement, :pending, amount: 5000) }
      let_it_be(:disbursement2) { create(:disbursement, :pending, amount: 7500) }
      let_it_be(:disbursement3) { create(:disbursement, :pending, amount: 2500) }

      before do
        allow(ColumnService).to receive(:post)
      end

      it "processes all pending disbursements" do
        expect(ColumnService).to receive(:post).exactly(6).times

        described_class.new.run

        expect(disbursement1.reload).to be_in_transit
        expect(disbursement2.reload).to be_in_transit
        expect(disbursement3.reload).to be_in_transit
      end
    end

    context "when a disbursement is rejected after the batch was loaded" do
      let!(:sent) { create(:disbursement, :pending, amount: 5000) }
      let!(:rejected_meanwhile) { create(:disbursement, :pending, amount: 7500) }

      it "doesn't send it" do
        allow(ColumnService).to receive(:post) do
          other = Disbursement.find(rejected_meanwhile.id)
          other.mark_rejected! if other.pending?
        end

        described_class.new.run

        expect(ColumnService).to have_received(:post).twice
        expect(ColumnService).not_to have_received(:post).with("/transfers/book", hash_including(idempotency_key: "#{rejected_meanwhile.id}_outgoing"))
        expect(sent.reload).to be_in_transit
        expect(rejected_meanwhile.reload).to be_rejected
      end
    end

    context "with a repayment split's transfers" do
      let(:event) { create(:event) }
      let(:sender) { create(:event) }
      let(:user) { create(:user) }
      let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00) }
      let!(:split) do
        create(:organizer_position, user:, event:, role: :member)
        create(:organizer_position, user:, event: sender, role: :member)
        income = create(:canonical_transaction, event:, amount_cents: 150_00).ledger_item
        income.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
        expense = create(:canonical_transaction, event:, amount_cents: -100_00).ledger_item
        RepaymentService::Split.new(ledger_item: income.reload, amounts_by_hashid: { expense.reload.hashid => "100.00" }, created_by: user).run
      end

      it "sends them all" do
        allow(ColumnService).to receive(:post)

        described_class.new.run

        expect(ColumnService).to have_received(:post).exactly(6).times
        expect(split.disbursements.reload).to all(be_in_transit)
      end

      it "sends none of them when the split is rejected after the batch was loaded" do
        # What the job had loaded, still reading as pending, when one of them is rejected.
        batch = Disbursement.pending
        stale = batch.to_a
        allow(batch).to receive(:find_each) { |*, &block| stale.each(&block) }
        allow(Disbursement).to receive(:pending).and_return(batch)
        Disbursement.find(stale.first.id).mark_rejected!(create(:user, :make_admin))
        expect(stale).to all(be_pending)
        expect(ColumnService).not_to receive(:post)

        described_class.new.run

        expect(split.disbursements.reload).to all(be_rejected)
        expect(split.reload).to be_canceled
      end
    end

    context "with non-pending disbursements" do
      let_it_be(:reviewing_disbursement) { create(:disbursement) }
      let_it_be(:in_transit_disbursement) { create(:disbursement, :in_transit) }
      let_it_be(:deposited_disbursement) { create(:disbursement, :deposited) }

      it "does not process non-pending disbursements" do
        expect(ColumnService).not_to receive(:post)

        described_class.new.run
      end
    end

    context "with a mix of pending and non-pending disbursements" do
      let_it_be(:pending_disbursement) { create(:disbursement, :pending, amount: 10000) }
      let_it_be(:reviewing_disbursement) { create(:disbursement) }
      let_it_be(:in_transit_disbursement) { create(:disbursement, :in_transit) }

      before do
        allow(ColumnService).to receive(:post)
      end

      it "only processes pending disbursements" do
        expect(ColumnService).to receive(:post).twice

        described_class.new.run

        expect(pending_disbursement.reload).to be_in_transit
        expect(reviewing_disbursement.reload).to be_reviewing
        expect(in_transit_disbursement.reload).to be_in_transit
      end
    end
  end
end
