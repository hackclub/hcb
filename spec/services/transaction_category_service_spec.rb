# frozen_string_literal: true

require "rails_helper"

RSpec.describe TransactionCategoryService do
  describe ".new" do
    it "rejects unsupported objects" do
      expect do
        described_class.new(model: Object.new)
      end.to raise_error(ArgumentError, "unsupported model type: Object")
    end
  end

  describe "set!" do
    context "for canonical pending transactions" do
      it "sets the category and mapping if slug is present" do
        cpt = create(:canonical_pending_transaction)

        described_class.new(model: cpt).set!(slug: "rent")

        expect(cpt.category.slug).to eq("rent")
        expect(cpt.category_mapping.assignment_strategy).to eq("automatic")
      end

      it "allows the assignment strategy to be set" do
        cpt = create(:canonical_pending_transaction)

        described_class.new(model: cpt).set!(slug: "rent", assignment_strategy: "manual")

        expect(cpt.category.slug).to eq("rent")
        expect(cpt.category_mapping.assignment_strategy).to eq("manual")
      end

      it "clears the category and mapping if slug is blank" do
        cpt = create(:canonical_pending_transaction, category_slug: "rent")

        described_class.new(model: cpt).set!(slug: "")

        cpt.reload
        expect(cpt.category).to be_nil
        expect(cpt.category_mapping).to be_nil
      end
    end

    context "for canonical transactions" do
      it "sets the category and mapping if slug is present" do
        ct = create(:canonical_transaction)

        described_class.new(model: ct).set!(slug: "rent")

        expect(ct.category.slug).to eq("rent")
        expect(ct.category_mapping.assignment_strategy).to eq("automatic")
      end

      it "allows the assignment strategy to be set" do
        ct = create(:canonical_transaction)

        described_class.new(model: ct).set!(slug: "rent", assignment_strategy: "manual")

        expect(ct.category.slug).to eq("rent")
        expect(ct.category_mapping.assignment_strategy).to eq("manual")
      end

      it "clears the category and mapping if slug is blank" do
        ct = create(:canonical_transaction, category_slug: "rent")

        described_class.new(model: ct).set!(slug: "")

        ct.reload
        expect(ct.category).to be_nil
        expect(ct.category_mapping).to be_nil
      end
    end

    it "does not modify manual transactions" do
      ct = create(:canonical_transaction)

      # Perform an initial manual assignment
      described_class.new(model: ct).set!(slug: "rent", assignment_strategy: "manual")
      ct.reload
      expect(ct.category.slug).to eq("rent")
      expect(ct.category_mapping).to be_manual

      # Attempt to change it with an automatic assignment
      described_class.new(model: ct).set!(slug: "utilities", assignment_strategy: "automatic")
      ct.reload
      expect(ct.category.slug).to eq("rent")
      expect(ct.category_mapping).to be_manual

      # Actually change it with a manual assignment
      described_class.new(model: ct).set!(slug: "utilities", assignment_strategy: "manual")
      ct.reload
      expect(ct.category.slug).to eq("utilities")
      expect(ct.category_mapping).to be_manual
    end
  end

  describe "sync_from_stripe!" do
    context "for canonical transactions" do
      it "sets the category based on our mapping" do
        ct = create(
          :canonical_transaction,
          transaction_source: create(
            :raw_stripe_transaction,
            stripe_merchant_category: "bakeries",
          )
        )

        described_class.new(model: ct).sync_from_stripe!

        ct.reload
        expect(ct.category.slug).to eq("food-fun")
        expect(ct.category_mapping.assignment_strategy).to eq("automatic")
      end

      it "leaves the current category intact if one exists" do
        ct = create(
          :canonical_transaction,
          category_slug: "rent",
          transaction_source: create(
            :raw_stripe_transaction,
            stripe_merchant_category: "bakeries",
          )
        )

        described_class.new(model: ct).sync_from_stripe!

        ct.reload
        expect(ct.category.slug).to eq("rent")
      end

      it "ignores non-stripe transactions" do
        ct = create(:canonical_transaction)

        described_class.new(model: ct).sync_from_stripe!

        expect(ct.reload.category).to be_nil
      end

      it "ignores unmapped categories" do
        ct = create(
          :canonical_transaction,
          transaction_source: create(
            :raw_stripe_transaction,
            stripe_merchant_category: "definitely-not-a-thing",
          )
        )

        described_class.new(model: ct).sync_from_stripe!

        expect(ct.reload.category).to be_nil
      end
    end

    context "for canonical pending transactions" do
      it "sets the category based on our mapping" do
        cpt = create(
          :canonical_pending_transaction,
          raw_pending_stripe_transaction: create(
            :raw_pending_stripe_transaction,
            stripe_merchant_category: "bakeries",
          )
        )

        described_class.new(model: cpt).sync_from_stripe!

        cpt.reload
        expect(cpt.category.slug).to eq("food-fun")
        expect(cpt.category_mapping.assignment_strategy).to eq("automatic")
      end

      it "leaves the current category intact if one exists" do
        cpt = create(
          :canonical_pending_transaction,
          category_slug: "rent",
          raw_pending_stripe_transaction: create(
            :raw_pending_stripe_transaction,
            stripe_merchant_category: "bakeries",
          )
        )

        described_class.new(model: cpt).sync_from_stripe!

        cpt.reload
        expect(cpt.category.slug).to eq("rent")
      end

      it "ignores non-stripe transactions" do
        cpt = create(:canonical_pending_transaction)

        described_class.new(model: cpt).sync_from_stripe!

        expect(cpt.reload.category).to be_nil
      end

      it "ignores unmapped categories" do
        cpt = create(
          :canonical_pending_transaction,
          raw_pending_stripe_transaction: create(
            :raw_pending_stripe_transaction,
            stripe_merchant_category: "definitely-not-a-thing",
          )
        )

        described_class.new(model: cpt).sync_from_stripe!

        expect(cpt.reload.category).to be_nil
      end
    end
  end
  describe "sync_from_card_charge!" do
    let(:stripe_card) { create(:stripe_card, :with_stripe_id) }
    let(:raw_pending_stripe_transaction) { create(:raw_pending_stripe_transaction, stripe_transaction_id: "iauth_refunded") }
    let(:original) { create(:raw_stripe_transaction, stripe_authorization_id: "iauth_refunded", stripe_card:) }
    let(:refund) { create(:raw_stripe_transaction, :refund, stripe_authorization_id: "iauth_refunded", stripe_card:) }
    let(:refund_transaction) { create(:canonical_transaction, transaction_source: refund) }

    before do
      create(:canonical_pending_transaction, raw_pending_stripe_transaction:, category_slug: "rent")
    end

    it "copies the category of the charge's settled transaction over its pending one" do
      original_transaction = create(:canonical_transaction, transaction_source: original, category_slug: "food-fun")
      original_transaction.category_mapping.update!(assignment_strategy: "manual")

      described_class.new(model: refund_transaction).sync_from_card_charge!

      refund_transaction.reload
      expect(refund_transaction.category.slug).to eq("food-fun")
      expect(refund_transaction.category_mapping.assignment_strategy).to eq("manual")
    end

    it "falls back to the charge's pending transaction" do
      create(:canonical_transaction, transaction_source: original)

      described_class.new(model: refund_transaction).sync_from_card_charge!

      refund_transaction.reload
      expect(refund_transaction.category.slug).to eq("rent")
      expect(refund_transaction.category_mapping.assignment_strategy).to eq("automatic")
    end

    it "leaves the current category intact if one exists" do
      create(:canonical_transaction, transaction_source: original, category_slug: "food-fun")
      refund_transaction = create(:canonical_transaction, transaction_source: refund, category_slug: "server-hosting")

      described_class.new(model: refund_transaction).sync_from_card_charge!

      expect(refund_transaction.reload.category.slug).to eq("server-hosting")
    end

    it "does nothing when nothing on the charge is categorized" do
      TransactionCategoryMapping.delete_all
      create(:canonical_transaction, transaction_source: original)

      described_class.new(model: refund_transaction).sync_from_card_charge!

      expect(refund_transaction.reload.category).to be_nil
    end

    it "ignores transactions that are not on a card charge" do
      ct = create(:canonical_transaction)

      described_class.new(model: ct).sync_from_card_charge!

      expect(ct.reload.category).to be_nil
    end
  end

  describe "sync_from_gusto!" do
    def column_transaction(memo, **attrs)
      create(:canonical_transaction, memo:, transaction_source_type: "RawColumnTransaction", **attrs)
    end

    {
      "GUSTO NET 123456"         => "payroll-payroll-taxes",
      "GUSTO PAYROLL NET 123456" => "payroll-payroll-taxes",
      "GUSTO TAX 123456"         => "payroll-payroll-taxes",
      "GUSTO PAYROLL TAX 123456" => "payroll-payroll-taxes",
      "GUSTO PAYROLL TLR 123456" => "payroll-payroll-taxes",
      "GUSTO PAYROLL PAR 123456" => "payroll-payroll-taxes",
      "GUSTO REM 123456"         => "payroll-payroll-taxes",
      "GUSTO IRD 123456"         => "payroll-payroll-taxes",
      "GUSTO PAYROLL IRD 123456" => "payroll-payroll-taxes",
      "GUSTO IED 123456"         => "payroll-payroll-taxes",
      "GUSTO CND 123456"         => "professional-fees-contractors",
      "GUSTO PAYROLL CND 123456" => "professional-fees-contractors",
      "GUSTO FEE 123456"         => "other-fees",
    }.each do |memo, slug|
      it "categorizes #{memo.inspect} as #{slug}" do
        ct = column_transaction(memo)

        described_class.new(model: ct).sync_from_gusto!

        expect(ct.reload.category.slug).to eq(slug)
        expect(ct.category_mapping.assignment_strategy).to eq("automatic")
      end
    end

    it "matches regardless of case, spacing, or where the number is" do
      ct = column_transaction("Gusto  Payroll 987 TLR ")

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category.slug).to eq("payroll-payroll-taxes")
    end

    it "leaves Gusto codes that aren't listed uncategorized" do
      ct = column_transaction("GUSTO ICD 123456")

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category).to be_nil
    end

    it "leaves the current category intact if one exists" do
      ct = column_transaction("GUSTO NET 123456", category_slug: "rent")

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category.slug).to eq("rent")
    end

    it "doesn't give a category another transaction on its ledger item disagrees with" do
      ledger_item = create(:ledger_item)
      ct = column_transaction("GUSTO NET 123456", ledger_item:)
      create(:canonical_pending_transaction, ledger_item:, category_slug: "hr")

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category).to be_nil
    end

    it "gives the category another transaction on its ledger item already has" do
      ledger_item = create(:ledger_item)
      ct = column_transaction("GUSTO NET 123456", ledger_item:)
      create(:canonical_pending_transaction, ledger_item:, category_slug: "payroll-payroll-taxes")

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category.slug).to eq("payroll-payroll-taxes")
    end

    # RawColumnTransaction#canonize settles, then syncs, on the same object.
    it "keeps the category settling copied from the pending transaction" do
      ct = column_transaction("GUSTO NET 123456")
      cpt = create(:canonical_pending_transaction, category_slug: "rent")
      CanonicalPendingTransactionService::Settle.new(canonical_transaction: ct, canonical_pending_transaction: cpt).run!

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category.slug).to eq("rent")
    end

    it "ignores transactions that aren't from Column" do
      ct = create(:canonical_transaction, memo: "GUSTO NET 123456")

      described_class.new(model: ct).sync_from_gusto!

      expect(ct.reload.category).to be_nil
    end

    it "categorizes a pending Column transaction" do
      raw_pending_column_transaction = RawPendingColumnTransaction.create!(
        column_id: "acht_gusto",
        amount_cents: -100,
        date_posted: Date.current,
        column_transaction: { "company_name" => "GUSTO", "company_entry_description" => "CND 123456" },
        column_event_type: "ach.incoming_transfer.settled",
      )
      cpt = create(:canonical_pending_transaction, memo: raw_pending_column_transaction.memo, raw_pending_column_transaction:)

      described_class.new(model: cpt).sync_from_gusto!

      expect(cpt.reload.category.slug).to eq("professional-fees-contractors")
    end

    it "ignores pending transactions that aren't from Column" do
      cpt = create(:canonical_pending_transaction, memo: "GUSTO NET 123456")

      described_class.new(model: cpt).sync_from_gusto!

      expect(cpt.reload.category).to be_nil
    end
  end
end
