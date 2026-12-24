# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Item, type: :model do
  include DonationSupport

  describe "associations" do
    it "has many ledger_mappings" do
      item = Ledger::Item.new
      expect(item).to respond_to(:ledger_mappings)
    end

    it "has one primary_mapping" do
      item = Ledger::Item.new
      expect(item).to respond_to(:primary_mapping)
    end

    it "has one primary_ledger through primary_mapping" do
      item = Ledger::Item.new
      expect(item).to respond_to(:primary_ledger)
    end

    describe "primary_ledger association" do
      let_it_be(:primary_ledger) do
        # Event automatically creates a primary ledger
        create(:event).ledger
      end
      let(:non_primary_ledger) do
        l = ::Ledger.new(primary: false)
        l.save(validate: false)
        l
      end

      it "returns the ledger from the primary mapping" do
        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: item,
          on_primary_ledger: true
        )

        expect(item.primary_ledger).to eq(primary_ledger)
      end

      it "returns nil when no primary mapping exists" do
        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        Ledger::Mapping.create!(
          ledger: non_primary_ledger,
          ledger_item: item,
          on_primary_ledger: false
        )

        expect(item.primary_ledger).to be_nil
      end

      it "only returns the primary ledger, not non-primary ledgers" do
        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: item,
          on_primary_ledger: true
        )
        Ledger::Mapping.create!(
          ledger: non_primary_ledger,
          ledger_item: item,
          on_primary_ledger: false
        )

        expect(item.primary_ledger).to eq(primary_ledger)
      end
    end
  end

  describe "validations" do
    it "requires amount_cents" do
      item = Ledger::Item.new(memo: "Test", datetime: Time.current)
      expect(item).not_to be_valid
      expect(item.errors[:amount_cents]).to include("can't be blank")
    end

    it "requires memo" do
      item = Ledger::Item.new(amount_cents: 1000, datetime: Time.current)
      expect(item).not_to be_valid
      expect(item.errors[:memo]).to include("can't be blank")
    end

    it "requires datetime" do
      item = Ledger::Item.new(amount_cents: 1000, memo: "Test")
      expect(item).not_to be_valid
      expect(item.errors[:datetime]).to include("can't be blank")
    end

    it "requires status" do
      item = Ledger::Item.new(amount_cents: 1000, memo: "Test", datetime: Time.current, status: nil)
      expect(item).not_to be_valid
      expect(item.errors[:status]).to include("can't be blank")
    end

    it "defaults status to pending" do
      expect(Ledger::Item.new.status).to eq("pending")
    end

    describe "linked_object_type" do
      let(:item) { Ledger::Item.new(amount_cents: 1000, memo: "Test", datetime: Time.current) }

      it "allows no linked object" do
        item.linked_object_type = nil
        expect(item).to be_valid
      end

      it "allows every model that can be a linked object" do
        Ledger::Item::LINKED_OBJECT_TYPES.each do |type|
          item.linked_object_type = type
          expect(item).to be_valid, "expected #{type} to be a valid linked_object_type"
        end
      end

      it "rejects a model that cannot be a linked object" do
        item.linked_object_type = "Event"
        expect(item).not_to be_valid
        expect(item.errors[:linked_object_type]).to include("is not included in the list")
      end

      it "lists exactly the models that declare has_one :ledger_item, as: :linked_object" do
        Rails.application.eager_load!

        declaring = ApplicationRecord.descendants.select do |model|
          model.reflect_on_association(:ledger_item)&.options&.dig(:as) == :linked_object
        end

        # Disbursement picks the association up from Disbursement::Shared, but
        # ledger items link to its Outgoing/Incoming lenses, never to it directly.
        types = declaring.map(&:polymorphic_name) - ["Disbursement"]

        expect(types.sort).to eq(Ledger::Item::LINKED_OBJECT_TYPES)
      end
    end

    describe "primary_ledger association" do
      it "can be created without a primary_ledger" do
        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        expect(item).to be_valid
        expect(item.primary_ledger).to be_nil
      end

      it "can have a primary_ledger when mapped" do
        item = create(:ledger_item, :with_primary_ledger)
        expect(item).to be_valid
        expect(item.primary_ledger).to be_present
      end

      it "primary_ledger is accessible through mapping" do
        primary_ledger = create(:event).ledger

        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: item,
          on_primary_ledger: true
        )

        item.reload
        expect(item).to be_valid
        expect(item.primary_ledger).to eq(primary_ledger)
      end

      # I can't think of a use case for this right now, but in theory there's
      # no reason why we can't support it. Potential use case might be admin
      # ledger audits that includes unmapped (to primary ledger) transactions
      it "can have only non-primary ledger mappings" do
        non_primary_ledger = ::Ledger.new(primary: false)
        non_primary_ledger.save(validate: false)

        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save!

        Ledger::Mapping.create!(
          ledger: non_primary_ledger,
          ledger_item: item,
          on_primary_ledger: false
        )

        item.reload
        expect(item).to be_valid
        expect(item.primary_ledger).to be_nil
        expect(item.all_ledgers).to contain_exactly(non_primary_ledger)
      end
    end

    describe "one primary mapping constraint" do
      it "allows an item to have exactly one primary mapping" do
        primary_ledger = create(:event).ledger

        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        mapping = Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: item,
          on_primary_ledger: true
        )

        item.reload
        expect(item.ledger_mappings.where(on_primary_ledger: true).count).to eq(1)
        expect(item.primary_mapping).to eq(mapping)
      end

      it "does not allow an item to have multiple primary mappings" do
        primary_ledger1 = create(:event).ledger
        primary_ledger2 = create(:event).ledger

        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        # Create first primary mapping
        Ledger::Mapping.create!(
          ledger: primary_ledger1,
          ledger_item: item,
          on_primary_ledger: true
        )

        # Try to create second primary mapping - should fail
        mapping2 = Ledger::Mapping.new(
          ledger: primary_ledger2,
          ledger_item: item,
          on_primary_ledger: true
        )

        expect(mapping2).not_to be_valid
        expect(mapping2.errors[:ledger_item_id]).to include("is already mapped on a primary ledger")
      end

      it "allows an item to have one primary mapping and multiple non-primary mappings" do
        primary_ledger = create(:event).ledger

        non_primary_ledger1 = ::Ledger.new(primary: false)
        non_primary_ledger1.save(validate: false)

        non_primary_ledger2 = ::Ledger.new(primary: false)
        non_primary_ledger2.save(validate: false)

        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        # Create primary mapping
        primary_mapping = Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: item,
          on_primary_ledger: true
        )

        # Create first non-primary mapping
        Ledger::Mapping.create!(
          ledger: non_primary_ledger1,
          ledger_item: item,
          on_primary_ledger: false
        )

        # Create second non-primary mapping
        Ledger::Mapping.create!(
          ledger: non_primary_ledger2,
          ledger_item: item,
          on_primary_ledger: false
        )

        item.reload
        expect(item.ledger_mappings.count).to eq(3)
        expect(item.ledger_mappings.where(on_primary_ledger: true).count).to eq(1)
        expect(item.ledger_mappings.where(on_primary_ledger: false).count).to eq(2)
        expect(item.primary_mapping).to eq(primary_mapping)
      end

      it "enforces one primary mapping at database level" do
        primary_ledger1 = create(:event).ledger
        primary_ledger2 = create(:event).ledger

        item = Ledger::Item.new(
          amount_cents: 1000,
          memo: "Test",
          datetime: Time.current
        )
        item.save(validate: false)

        # Create first primary mapping
        Ledger::Mapping.create!(
          ledger: primary_ledger1,
          ledger_item: item,
          on_primary_ledger: true
        )

        # Try to create second primary mapping with validation bypassed
        # Should fail at database level due to unique index
        expect {
          mapping2 = Ledger::Mapping.new(
            ledger: primary_ledger2,
            ledger_item: item,
            on_primary_ledger: true
          )
          mapping2.save(validate: false)
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end
    end
  end

  describe ".unmapped" do
    it "returns items without a primary mapping" do
      unmapped = create(:ledger_item)
      mapped = create(:ledger_item, :with_primary_ledger)
      secondary_only = create(:ledger_item)
      create(:ledger_mapping, ledger: create(:ledger), ledger_item: secondary_only)

      expect(described_class.unmapped).to contain_exactly(unmapped, secondary_only)
      expect(described_class.unmapped).not_to include(mapped)
    end
  end

  describe "#refresh!" do
    it "sets amount_cents to 0 when there are no transactions" do
      item = Ledger::Item.new(amount_cents: 999, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      item.refresh!
      item.reload

      expect(item.amount_cents).to eq(0)
    end

    it "sums canonical transaction amounts into amount_cents" do
      item = Ledger::Item.new(amount_cents: 0, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      create(:canonical_transaction, amount_cents: -500, ledger_item_id: item.id)
      create(:canonical_transaction, amount_cents: -300, ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.amount_cents).to eq(-800)
    end

    it "sets pending_at from the first CPT, settled_at from the last CT, and datetime from settled_at" do
      item = Ledger::Item.new(amount_cents: 0, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      first_cpt = create(:canonical_pending_transaction, date: 5.days.ago, created_at: 5.days.ago, ledger_item_id: item.id)
      create(:canonical_pending_transaction, date: 4.days.ago, created_at: 4.days.ago, ledger_item_id: item.id)
      create(:canonical_transaction, date: 3.days.ago, created_at: 3.days.ago, ledger_item_id: item.id)
      last_ct = create(:canonical_transaction, date: 2.days.ago, created_at: 2.days.ago, ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.pending_at).to be_within(1.second).of(first_cpt.created_at)
      expect(item.settled_at).to be_within(1.second).of(last_ct.created_at)
      expect(item.datetime).to be_within(1.second).of(last_ct.created_at)
    end

    it "falls back to pending_at for datetime when there are no canonical transactions" do
      item = Ledger::Item.new(amount_cents: 0, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      cpt = create(:canonical_pending_transaction, date: 5.days.ago, created_at: 5.days.ago, ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.settled_at).to be_nil
      expect(item.datetime).to be_within(1.second).of(cpt.created_at)
    end

    it "updates amount_cents and updates receipt_required" do
      # The primary ledger's plan requires receipts, so a negative amount makes
      # the item's receipt_required.
      primary_ledger = create(:event).ledger

      item = Ledger::Item.new(amount_cents: 999, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      Ledger::Mapping.create!(
        ledger: primary_ledger,
        ledger_item: item,
        on_primary_ledger: true
      )

      create(:canonical_transaction, amount_cents: -500, ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.amount_cents).to eq(-500)
      expect(item.receipt_required).to eq(true)
    end

    it "does not require a receipt for a Gusto payroll debit" do
      primary_ledger = create(:event).ledger

      item = Ledger::Item.new(amount_cents: 0, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      Ledger::Mapping.create!(
        ledger: primary_ledger,
        ledger_item: item,
        on_primary_ledger: true
      )

      create(:canonical_transaction, amount_cents: -500, memo: "GUSTO NET  PAY", transaction_source_type: "RawColumnTransaction", ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.receipt_required).to eq(false)
    end

    it "still requires a receipt when GUSTO only appears later in the memo" do
      primary_ledger = create(:event).ledger

      item = Ledger::Item.new(amount_cents: 0, memo: "Test", datetime: Time.current)
      item.save(validate: false)

      Ledger::Mapping.create!(
        ledger: primary_ledger,
        ledger_item: item,
        on_primary_ledger: true
      )

      create(:canonical_transaction, amount_cents: -500, memo: "PAYMENT TO GUSTO", transaction_source_type: "RawColumnTransaction", ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.receipt_required).to eq(true)
    end

    it "overrides the system memo with the custom memo in the memo column" do
      stub_donation_payment_intent_creation
      donation = create(:donation)

      item = Ledger::Item.new(
        amount_cents: 1000,
        memo: "Initial",
        datetime: Time.current,
        linked_object: donation
      )
      item.save(validate: false)

      item.refresh!
      item.reload

      # Without a custom memo, the memo column falls back to the system memo
      expect(item.system_memo).to eq("Donation from #{donation.smart_memo}")
      expect(item.memo).to eq(item.system_memo)

      item.update!(custom_memo: "Custom memo")
      item.refresh!
      item.reload

      expect(item.system_memo).to eq("Donation from #{donation.smart_memo}")
      expect(item.memo).to eq("Custom memo")
    end

    it "normalizes a blank custom memo to nil so the memo falls back to the system memo" do
      stub_donation_payment_intent_creation
      donation = create(:donation)

      item = Ledger::Item.new(
        amount_cents: 1000,
        memo: "Initial",
        datetime: Time.current,
        linked_object: donation
      )
      item.save(validate: false)

      item.update!(custom_memo: "  ")
      item.refresh!
      item.reload

      expect(item.custom_memo).to be_nil
      expect(item.memo).to eq(item.system_memo)

      item.update!(custom_memo: "  Custom memo  ")
      expect(item.custom_memo).to eq("Custom memo")
    end
  end

  describe "intended status" do
    it "is intended when the item has a linked object but no transactions" do
      stub_donation_payment_intent_creation
      donation = create(:donation)

      item = Ledger::Item.new(amount_cents: 0, memo: "Initial", datetime: Time.current, linked_object: donation)
      item.save(validate: false)

      item.refresh!
      item.reload

      expect(item.status).to eq("intended")
      expect(item.amount_cents).to eq(0)
      # intended_at is set and drives datetime while the item is intended.
      expect(item.intended_at).to be_present
      expect(item.datetime).to be_within(1.second).of(item.intended_at)
    end

    it "is no longer intended once a canonical pending transaction maps in" do
      stub_donation_payment_intent_creation
      donation = create(:donation)

      item = Ledger::Item.new(amount_cents: 0, memo: "Initial", datetime: Time.current, linked_object: donation)
      item.save(validate: false)
      create(:canonical_pending_transaction, ledger_item_id: item.id)

      item.refresh!
      item.reload

      expect(item.status).not_to eq("intended")
      # intended_at is cleared once a transaction maps in (like pending_at/settled_at).
      expect(item.intended_at).to be_nil
    end

    it "is not intended when there is no linked object" do
      item = Ledger::Item.new(amount_cents: 0, memo: "Initial", datetime: Time.current)
      item.save(validate: false)

      item.refresh!
      item.reload

      expect(item.status).to eq("pending")
    end
  end

  describe "account verification detection" do
    # Pins memo/amount/linked_object_type past the refresh! callbacks (which
    # recompute them from canonical transactions these items don't have),
    # mirroring the shared ledger specs. A null linked_object_type marks a raw
    # bank transaction, which is what account-verification micro-deposits are.
    def acctverify_item(memo:, amount_cents:, linked_object_type: nil)
      item = create(:ledger_item)
      item.update_columns(memo:, amount_cents:, linked_object_type:)
      item.reload
    end

    describe "#likely_account_verification_related?" do
      it "is true for a sub-$1 raw bank transaction whose memo names a verification" do
        expect(acctverify_item(memo: "ACCTVERIFY deposit", amount_cents: 12)).to be_likely_account_verification_related
      end

      it "matches the other known memo variants case-insensitively" do
        ["sdv-vrfy", "AMTS: 0.12", "validation", "verify"].each do |memo|
          expect(acctverify_item(memo:, amount_cents: -12)).to be_likely_account_verification_related
        end
      end

      it "is false when the amount is $1 or more" do
        expect(acctverify_item(memo: "ACCTVERIFY deposit", amount_cents: 100)).not_to be_likely_account_verification_related
      end

      it "is false when the transaction has a linked object" do
        expect(acctverify_item(memo: "ACCTVERIFY deposit", amount_cents: 12, linked_object_type: "Invoice")).not_to be_likely_account_verification_related
      end

      it "is false when the memo does not name a verification" do
        expect(acctverify_item(memo: "Coffee", amount_cents: 12)).not_to be_likely_account_verification_related
      end
    end
  end

  describe "#absorb" do
    let(:item) { create(:ledger_item) }
    let(:other) { create(:ledger_item, :with_primary_ledger) }

    it "moves the other item's transactions onto this item and destroys the other item" do
      own_ct = create(:canonical_transaction, amount_cents: -100, ledger_item_id: item.id)
      ct = create(:canonical_transaction, amount_cents: -500, ledger_item_id: other.id)
      cpt = create(:canonical_pending_transaction, amount_cents: -300, ledger_item_id: other.id)

      item.absorb(other)

      item.reload
      expect(item.canonical_transactions).to contain_exactly(own_ct, ct)
      expect(item.canonical_pending_transactions).to contain_exactly(cpt)
      expect(item.ct_count).to eq(2)
      expect(item.cpt_count).to eq(1)
      expect(item.amount_cents).to eq(-900)

      expect(Ledger::Item.exists?(other.id)).to be(false)
      expect(Ledger::Mapping.where(ledger_item_id: other.id)).not_to exist
    end

    it "moves the transactions through their callbacks, so the move is versioned", versioning: true do
      ct = create(:canonical_transaction, amount_cents: -500, ledger_item_id: other.id)
      cpt = create(:canonical_pending_transaction, amount_cents: -300, ledger_item_id: other.id)

      item.absorb(other)

      expect(ct.reload.versions.last.changeset).to include("ledger_item_id" => [other.id, item.id])
      expect(cpt.reload.versions.last.changeset).to include("ledger_item_id" => [other.id, item.id])
    end

    def attach_receipt(receiptable)
      Receipt.create!(receiptable:, user: create(:user), upload_method: :transaction_page,
                      file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })
    end

    it "moves the other item's comments, receipts and tags onto this item" do
      event = other.primary_ledger.event
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)

      comment = create(:comment, commentable: other)
      deleted_comment = create(:comment, commentable: other)
      deleted_comment.destroy!
      receipt = attach_receipt(other)
      shared_tag = create(:tag, event:)
      moved_tag = create(:tag, event:)
      Ledger::Item::Tag.create!(ledger_item: item, tag: shared_tag)
      Ledger::Item::Tag.create!(ledger_item: other, tag: shared_tag)
      Ledger::Item::Tag.create!(ledger_item: other, tag: moved_tag)

      item.absorb(other)

      item.reload
      expect(item.comments).to contain_exactly(comment)
      expect(Comment.with_deleted.find(deleted_comment.id).commentable).to eq(item)
      expect(item.receipts).to contain_exactly(receipt)
      expect(item.tags).to contain_exactly(shared_tag, moved_tag)
      expect(item.comment_count).to eq(1)
      expect(item.receipt_count).to eq(1)

      expect(Ledger::Item.exists?(other.id)).to be(false)
      expect(Ledger::Item::Tag.where(ledger_item_id: other.id)).not_to exist
    end

    it "moves comments without marking them edited", versioning: true do
      comment = create(:comment, commentable: other)

      item.absorb(other)

      expect(comment.reload.commentable).to eq(item)
      expect(comment).not_to be_edited
    end

    it "carries the absorbed item's no/lost receipt mark over" do
      marked_at = 2.days.ago.change(usec: 0)
      other.update!(marked_no_or_lost_receipt_at: marked_at)

      item.absorb(other)

      expect(item.reload.marked_no_or_lost_receipt_at).to eq(marked_at)
    end

    it "keeps this item's own no/lost receipt mark" do
      marked_at = 2.days.ago.change(usec: 0)
      item.update!(marked_no_or_lost_receipt_at: marked_at)
      other.update!(marked_no_or_lost_receipt_at: 1.day.ago)

      item.absorb(other)

      expect(item.reload.marked_no_or_lost_receipt_at).to eq(marked_at)
    end

    it "drops tags from an organization this item isn't on" do
      Ledger::Mapping.create!(ledger: create(:event).ledger, ledger_item: item, on_primary_ledger: true)
      Ledger::Item::Tag.create!(ledger_item: other, tag: create(:tag, event: other.primary_ledger.event))

      item.absorb(other)

      expect(item.reload.tags).to be_empty
    end

    it "refuses to absorb an item with a linked object and leaves it untouched" do
      stub_donation_payment_intent_creation
      other = create(:ledger_item, linked_object: create(:donation))
      ct = create(:canonical_transaction, amount_cents: -500, ledger_item_id: other.id)

      expect { item.absorb(other) }.to raise_error(ArgumentError, /linked object/)

      expect(Ledger::Item.exists?(other.id)).to be(true)
      expect(ct.reload.ledger_item).to eq(other)
      expect(item.reload.canonical_transactions).to be_empty
    end

    it "refuses to absorb itself" do
      expect { item.absorb(item) }.to raise_error(ArgumentError, /itself/)

      expect(Ledger::Item.exists?(item.id)).to be(true)
    end

    it "refuses to absorb into an unsaved item, rather than saving it as a side effect" do
      unsaved = Ledger::Item.new(amount_cents: 0, memo: "Unsaved", datetime: Time.current)
      ct = create(:canonical_transaction, amount_cents: -500, ledger_item_id: other.id)

      expect { unsaved.absorb(other) }.to raise_error(ArgumentError, /persisted/)

      expect(unsaved).to be_new_record
      expect(ct.reload.ledger_item).to eq(other)
    end

    it "refuses to absorb an unsaved item" do
      unsaved = Ledger::Item.new(amount_cents: 0, memo: "Unsaved", datetime: Time.current)

      expect { item.absorb(unsaved) }.to raise_error(ArgumentError, /persisted/)
    end

    it "rolls the whole merge back when something else still references the absorbed item" do
      ct = create(:canonical_transaction, amount_cents: -500, ledger_item_id: other.id)
      comment = create(:comment, commentable: other)
      receipt = attach_receipt(other)
      Admin::LedgerAudit::Task.create!(ledger_item: other)

      expect { item.absorb(other) }.to raise_error(ActiveRecord::InvalidForeignKey)

      expect(Ledger::Item.exists?(other.id)).to be(true)
      expect(ct.reload.ledger_item).to eq(other)
      expect(comment.reload.commentable).to eq(other)
      expect(receipt.reload.receiptable).to eq(other)
      expect(Ledger::Mapping.where(ledger_item_id: other.id)).to exist
      expect(item.reload.canonical_transactions).to be_empty
    end

    # #absorb destroys the absorbed item, so every association on Ledger::Item
    # has to be accounted for: moved to the absorbing item, destroyed with the
    # absorbed one, allowed to block the merge, or shown to need nothing.
    # Adding an association to the model fails this spec until it has been
    # thought through (and #absorb changed, if it has to do something about
    # it) and recorded here with the outcome.
    it "accounts for every association on the absorbed item" do
      considered = {
        # Moved to the absorbing item, one at a time through the CT/CPT
        # callbacks, so both items are touched and PaperTrail records the move.
        canonical_transactions: "moved",
        canonical_pending_transactions: "moved",

        # Moved to the absorbing item with update_all, as the HcbCode to
        # Ledger::Item backfills did, so they aren't versioned or logged as edits.
        comments: "moved, soft-deleted ones included",
        receipts: "moved, along with the no/lost receipt mark if this item has none",
        ledger_item_tags: "moved unless this item already has the tag; then pruned to this item's event",
        tags: "through ledger_item_tags",

        # Destroyed with the absorbed item.
        ledger_mappings: "destroyed first; they reference the item with a plain foreign key",
        primary_mapping: "subset of ledger_mappings",
        primary_ledger: "through primary_mapping; the ledger itself is untouched",
        all_ledgers: "through ledger_mappings; the ledgers themselves are untouched",
        tasks: "dependent: :destroy (IsTaskable)",
        suggested_pairings: "the database deletes them (on_delete: :cascade); the receipts stay in the bin, unsuggested",

        # Refused up front: a linked object is assigned once and never moves,
        # and the absorbing item may have its own.
        linked_object: "absorb raises before touching anything",

        # Block the merge: a plain foreign key to ledger_items makes destroy!
        # raise and roll the whole merge back, transactions included.
        admin_ledger_audit_tasks: "blocks the merge",
        repayments: "blocks the merge",
        repayment_disbursements: "through repayments",
        repaying_repayment: "blocks the merge",
        personal_transaction: "blocks the merge (and can only exist on an item linked to a CardCharge, which is refused anyway)",

        # Nothing to move.
        author: "cached column, recomputed from the transactions by the absorbing item's refresh!",
        versions: "PaperTrail, polymorphic with no foreign key; the absorbed item's history stays under its old id, ending with a destroy version",
        hcb_code: "not moved; the database nullifies hcb_codes.ledger_item_id when the item is deleted",
      }

      live = Ledger::Item.reflect_on_all_associations.map(&:name)

      expect(live).to match_array(considered.keys), <<~MSG
        Ledger::Item's associations don't match the list #absorb has been checked against.

          not yet considered: #{(live - considered.keys).inspect}
          no longer on the model: #{(considered.keys - live).inspect}

        Decide what #absorb should do with each new association (move it, destroy it,
        let it block the merge, or nothing), change #absorb if needed, and record it in
        this spec.
      MSG
    end
  end

  describe "CardCharge reversed/released mailer" do
    # Pins linked_object past the refresh! callbacks (which would otherwise
    # recompute status from this item's nonexistent canonical transactions),
    # mirroring the account-verification specs above.
    def card_charge_item
      item = create(:ledger_item)
      item.update_columns(linked_object_type: "CardCharge", linked_object_id: create(:raw_stripe_transaction).card_charge.id)
      item.reload
    end

    it "emails the cardholder when a card charge is reversed" do
      item = card_charge_item

      expect {
        item.update!(status: "reversed")
      }.to have_enqueued_mail(CardChargeMailer, :reversed)
    end

    it "emails the cardholder when a card charge authorization is released" do
      item = card_charge_item

      expect {
        item.update!(status: "released")
      }.to have_enqueued_mail(CardChargeMailer, :reversed)
    end

    it "does not email for other linked object types that reverse" do
      item = create(:ledger_item)
      item.update_columns(linked_object_type: "AchTransfer")
      item.reload

      expect {
        item.update!(status: "reversed")
      }.not_to have_enqueued_mail(CardChargeMailer, :reversed)
    end

    it "does not re-email when the item is saved again without a status change" do
      item = card_charge_item
      item.update!(status: "reversed")

      expect {
        item.update!(custom_memo: "Refunded")
      }.not_to have_enqueued_mail(CardChargeMailer, :reversed)
    end

    # An approved Stripe authorization as the webhook imports it: the raw
    # pending transaction, its canonical pending transaction mapped to the
    # card's event, and the ledger item that links them to a CardCharge.
    def approved_stripe_authorization
      stripe_card = create(:stripe_card, :with_stripe_id)
      raw_pending_stripe_transaction = create(
        :raw_pending_stripe_transaction, amount_cents: -45_00, date_posted: Date.current,
        stripe_transaction: {
          "card"                 => { "id" => stripe_card.stripe_id },
          "approved"             => true,
          "status"               => "closed",
          "authorization_method" => "online",
          "merchant_data"        => { "name" => "goBILDA", "category" => "bakeries" }
        }
      )
      cpt = PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction:).run
      PendingEventMappingEngine::Map::Single::Stripe.new(canonical_pending_transaction: cpt).run
      cpt
    end

    it "emails the cardholder once when an authorization is released, although the item is refreshed from more than one copy" do
      # Declining the authorization refreshes the item twice: the Ledger::Mapping
      # commit hook refreshes its own copy of the item before the copy map! was
      # called on gets its turn. Only the first may see the status change.
      cpt = approved_stripe_authorization

      expect {
        cpt.decline!
      }.to have_enqueued_mail(CardChargeMailer, :reversed).once

      expect(cpt.ledger_item.reload).to be_released
    end
  end

  describe "#author" do
    it "is nobody for an in-person donation, which the donor paid rather than the organizer who collected it" do
      stub_donation_payment_intent_creation
      donation = create(:donation, in_person: true, collected_by: create(:user))

      item = Ledger::Item.new(
        amount_cents: 1000,
        memo: "Initial",
        datetime: Time.current,
        linked_object: donation
      )
      item.save(validate: false)

      item.refresh!

      expect(item.reload.author).to be_nil
    end
  end

  describe "#receipt_count" do
    # Reimbursements are the one linked object whose receipts don't hang off
    # the HCB code: they're uploaded to the expense, and the payout's HCB code
    # never has any of its own.
    def attach_receipt_to(expense)
      receipt = Receipt.new(receiptable: expense, user: expense.report.user, upload_method: :expense_report)
      receipt.file.attach(
        io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/receipt.png"))),
        filename: "receipt.png", content_type: "image/png"
      )
      receipt.save!
      receipt
    end

    def payout_for(expense)
      expense.update_column(:aasm_state, "approved")
      expense.report.update_column(:aasm_state, "reimbursement_approved")

      Reimbursement::ExpensePayout.create!(amount_cents: -expense.amount_cents, event: expense.report.event, expense:)
    end

    let(:event) { create(:event) }
    let(:report) { create(:reimbursement_report, event:) }
    let(:expense) { create(:reimbursement_expense, report:, memo: "Snacks") }

    it "reads #receipts from the reimbursed expense, ignoring its own preloaded association" do
      receipt = attach_receipt_to(expense)

      item = Ledger::Item.preload(:receipts).find(payout_for(expense).reload.ledger_item.id)

      expect(item.association(:receipts)).to be_loaded
      expect(item.receipts).to contain_exactly(receipt)
    end

    it "counts the receipts uploaded to the reimbursed expense" do
      attach_receipt_to(expense)
      attach_receipt_to(expense)

      item = payout_for(expense).reload.ledger_item

      expect(item.receipt_count).to eq(2)
    end

    it "recounts when a receipt is added to the expense after it has been paid out" do
      item = payout_for(expense).reload.ledger_item
      expect(item.receipt_count).to eq(0)

      attach_receipt_to(expense)

      expect(item.reload.receipt_count).to eq(1)
    end

    it "recounts when a receipt is removed from the expense" do
      receipt = attach_receipt_to(expense)
      item = payout_for(expense).reload.ledger_item
      expect(item.receipt_count).to eq(1)

      receipt.destroy!

      expect(item.reload.receipt_count).to eq(0)
    end
  end

  describe "as a commentable" do
    let(:event) { create(:event) }
    let(:item) { create(:ledger_item) }

    before { create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item) }

    describe "#comments" do
      it "holds the comments left on the item itself, not on its HCB code" do
        hcb_code = create(:hcb_code, ledger_item: item)
        own = create(:comment, commentable: item)
        create(:comment, commentable: hcb_code)

        expect(item.reload.comments).to contain_exactly(own)
      end

      it "keeps the item from being destroyed while it has comments" do
        item = create(:ledger_item)
        create(:comment, commentable: item)

        expect(item.reload.destroy).to be(false)
        expect(item.errors[:base]).to be_present
        expect(item.reload).to be_persisted
      end
    end

    describe "#shared_commentable" do
      let(:disbursement) { create(:disbursement) }

      it "is the transfer for the item on either side of it" do
        outgoing = create(:ledger_item, linked_object: disbursement.outgoing_disbursement)
        incoming = create(:ledger_item, linked_object: disbursement.incoming_disbursement)

        expect(outgoing.shared_commentable).to eq(disbursement)
        expect(incoming.shared_commentable).to eq(disbursement)
        expect(outgoing).to be_shared_commentable
      end

      it "is nil for any other item" do
        expect(item.shared_commentable).to be_nil
        expect(item).not_to be_shared_commentable
      end

      context "when the item is a payment's payout" do
        let(:funded_event) { create(:event, :with_positive_balance) }
        let(:payee) { create(:payee, event: funded_event, legal_entity: create(:legal_entity, :business)) }
        let(:payment) { create(:payment, :rejected, payee:) }
        let(:wire) { create(:wire, account_number: "DE89370400440532013000", event: funded_event) }

        before do
          stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
        end

        def item_for(wire)
          wire.ledger_item || create(:ledger_item, linked_object: wire)
        end

        it "is the payment" do
          create(:payment_attempt, :wire, payment:, payout: wire, aasm_state: "rejected", payout_method: create(:legal_entity_payout_method_wire, details: build(:wire_payout_method_details, account_number: "DE89370400440532013000", bic_code: "DEUTDEDB", recipient_country: :DE, address_city: "Berlin", address_postal_code: "10115", address_state: "Berlin")))
          payout_item = item_for(wire)

          expect(payout_item).to be_shared_commentable
          expect(payout_item.shared_commentable).to eq(payment)
        end

        it "is nil for a wire outside of a payment" do
          payout_item = item_for(wire)

          expect(payout_item).not_to be_shared_commentable
          expect(payout_item.shared_commentable).to be_nil
        end
      end
    end

    describe "#all_comments" do
      let(:disbursement) { create(:disbursement) }
      let(:item) { create(:ledger_item, linked_object: disbursement.outgoing_disbursement) }

      it "includes comments on the item and those shared with the other side of the transfer" do
        own = create(:comment, commentable: item)
        shared = create(:comment, commentable: disbursement)
        create(:comment, commentable: disbursement.incoming_disbursement.local_hcb_code)

        expect(item.reload.all_comments).to contain_exactly(own, shared)
      end
    end

    describe "#refresh!" do
      it "counts the item's comments, split by admin visibility" do
        create(:comment, commentable: item)
        create(:comment, commentable: item)
        create(:comment, commentable: item, admin_only: true)

        item.refresh!

        expect(item.comment_count).to eq(3)
        expect(item.not_admin_only_comment_count).to eq(2)
      end
    end

    describe "#comment_recipients_for" do
      let(:organizer) { create(:user).tap { |u| create(:organizer_position, user: u, event:) } }

      it "notifies the event's organizers and earlier commenters, except whoever left the comment" do
        organizer
        earlier_commenter = create(:user)
        create(:comment, commentable: item, user: earlier_commenter)
        comment = create(:comment, commentable: item, user: create(:user))

        expect(item.reload.comment_recipients_for(comment)).to contain_exactly(
          organizer.email_address_with_name,
          earlier_commenter.email_address_with_name
        )
      end

      it "doesn't notify people who only commented on the other side of a transfer" do
        disbursement = create(:disbursement)
        item = create(:ledger_item, linked_object: disbursement.outgoing_disbursement)
        create(:comment, commentable: disbursement, user: create(:user))
        comment = create(:comment, commentable: item, user: create(:user))

        expect(item.reload.comment_recipients_for(comment)).to be_empty
      end

      it "skips organizers who only want threads they're part of" do
        organizer.update!(comment_notifications: :my_threads)
        comment = create(:comment, commentable: item, user: create(:user))

        expect(item.reload.comment_recipients_for(comment)).to be_empty
      end

      it "only notifies auditors about an admin-only comment" do
        organizer
        admin = create(:user, :make_admin)
        create(:comment, commentable: item, user: admin)
        comment = create(:comment, commentable: item, user: create(:user, :make_admin), admin_only: true)

        expect(item.reload.comment_recipients_for(comment)).to contain_exactly(admin.email_address_with_name)
      end
    end

    describe "#comment_mentionable" do
      it "offers the event's organizers and earlier commenters" do
        organizer = create(:user).tap { |u| create(:organizer_position, user: u, event:) }
        commenter = create(:user)
        create(:comment, commentable: item, user: commenter)

        expect(item.reload.comment_mentionable).to include(organizer, commenter)
      end
    end

    describe "#comment_mailer_subject" do
      it "names the transaction" do
        expect(item.comment_mailer_subject).to eq("New comment on #{item.memo}.")
      end
    end
  end
end
