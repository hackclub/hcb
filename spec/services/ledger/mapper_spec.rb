# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Mapper do
  let(:item) do
    i = Ledger::Item.new(amount_cents: 1000, memo: "Test", datetime: Time.current)
    i.save(validate: false)
    i
  end

  subject(:mapper) { described_class.new(ledger_item: item) }

  describe "#run" do
    it "returns nil when no event or card grant can be calculated" do
      expect(mapper.run).to be_nil
      expect(item.primary_ledger).to be_nil
    end

    context "when an event can be calculated" do
      it "creates a primary ledger and mapping for the event" do
        event = create(:event)
        allow(mapper).to receive(:calculate_card_grant).and_return(nil)
        allow(mapper).to receive(:calculate_event).and_return(event)

        mapper.run
        item.reload

        expect(item.primary_ledger).to be_present
        expect(item.primary_ledger.primary?).to be true
        expect(item.primary_ledger.event).to eq(event)
      end
    end

    context "when a card grant can be calculated" do
      it "creates a primary ledger and mapping for the card grant" do
        event = create(:event, :with_positive_balance)
        card_grant = create(:card_grant, event:)
        allow(mapper).to receive(:calculate_card_grant).and_return(card_grant)

        mapper.run
        item.reload

        expect(item.primary_ledger).to be_present
        expect(item.primary_ledger.primary?).to be true
        expect(item.primary_ledger.card_grant).to eq(card_grant)
      end
    end

    context "when the item has a linked object but no transactions" do
      before do
        allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      end

      it "maps to the linked object's event" do
        invoice = create(:invoice)
        item.update!(linked_object: invoice, status: :intended)

        mapper.run
        item.reload

        expect(item.primary_ledger).to eq(invoice.event.ledger)
      end

      it "ignores the linked object's event once a transaction exists" do
        invoice = create(:invoice)
        item.update!(linked_object: invoice)
        # A CPT with no resolvable event; because a transaction now exists, the
        # linked object must not be consulted, so the item stays unmapped.
        create(:canonical_pending_transaction, ledger_item_id: item.id)

        mapper.run
        item.reload

        expect(item.primary_ledger).to be_nil
      end
    end

    it "reuses an existing ledger for the same event" do
      event = create(:event)
      existing_ledger = event.ledger # Event automatically creates a ledger

      allow(mapper).to receive(:calculate_card_grant).and_return(nil)
      allow(mapper).to receive(:calculate_event).and_return(event)

      mapper.run
      item.reload

      expect(item.primary_ledger).to eq(existing_ledger)
    end

    it "is idempotent" do
      event = create(:event)
      allow(mapper).to receive(:calculate_card_grant).and_return(nil)
      allow(mapper).to receive(:calculate_event).and_return(event)

      mapper.run
      expect { mapper.run }.not_to(change { Ledger::Mapping.count })
    end

    it "prefers a card grant over an event" do
      event = create(:event, :with_positive_balance)
      card_grant = create(:card_grant, event:)
      allow(mapper).to receive(:calculate_card_grant).and_return(card_grant)
      allow(mapper).to receive(:calculate_event).and_return(event)

      mapper.run
      item.reload

      expect(item.primary_ledger.card_grant).to eq(card_grant)
      expect(item.primary_ledger.event).to be_nil
    end

    it "records the mapping as made by the system" do
      event = create(:event)
      allow(mapper).to receive(:calculate_card_grant).and_return(nil)
      allow(mapper).to receive(:calculate_event).and_return(event)

      mapper.run
      item.reload

      expect(item.primary_mapping.mapped_by).to be_nil
      expect(item.primary_mapping.mapped_by_human?).to be false
    end

    context "when the primary mapping was made by a human" do
      it "does not remap the item" do
        original_event = create(:event)
        user = create(:user)
        Ledger::Mapping.map_primary!(ledger: original_event.ledger, ledger_item: item, mapped_by: user)

        new_event = create(:event)
        allow(mapper).to receive(:calculate_card_grant).and_return(nil)
        allow(mapper).to receive(:calculate_event).and_return(new_event)

        expect(mapper.run).to be_nil
        item.reload

        expect(item.primary_ledger).to eq(original_event.ledger)
        expect(item.primary_mapping.mapped_by).to eq(user)
      end
    end

    context "when the primary mapping was made by the system" do
      it "remaps the item when the calculated ledger changes" do
        original_event = create(:event)
        Ledger::Mapping.map_primary!(ledger: original_event.ledger, ledger_item: item, mapped_by: Ledger::Mapper::SYSTEM)

        new_event = create(:event)
        allow(mapper).to receive(:calculate_card_grant).and_return(nil)
        allow(mapper).to receive(:calculate_event).and_return(new_event)

        expect { mapper.run }.not_to(change { Ledger::Mapping.count })
        item.reload

        expect(item.primary_ledger).to eq(new_event.ledger)
      end

      it "keeps the existing mapping when no ledger can be calculated" do
        event = create(:event)
        Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: item, mapped_by: Ledger::Mapper::SYSTEM)

        allow(mapper).to receive(:calculate_card_grant).and_return(nil)
        allow(mapper).to receive(:calculate_event).and_return(nil)

        expect { mapper.run }.not_to raise_error
        item.reload

        expect(item.primary_ledger).to eq(event.ledger)
      end
    end

    it "does not touch non-primary mappings when mapping the primary ledger" do
      non_primary_ledger = create(:ledger)
      non_primary = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item: item, mapped_by: create(:user))

      event = create(:event)
      allow(mapper).to receive(:calculate_card_grant).and_return(nil)
      allow(mapper).to receive(:calculate_event).and_return(event)

      mapper.run
      non_primary.reload

      expect(non_primary.on_primary_ledger).to be false
      expect(non_primary.ledger).to eq(non_primary_ledger)
      expect(item.reload.primary_ledger).to eq(event.ledger)
    end

    context "with force: true" do
      it "overrides a mapping a human made" do
        human_mapped_event = create(:event)
        Ledger::Mapping.map_primary!(ledger: human_mapped_event.ledger, ledger_item: item, mapped_by: create(:user))

        calculated_event = create(:event)
        allow(mapper).to receive(:calculate_card_grant).and_return(nil)
        allow(mapper).to receive(:calculate_event).and_return(calculated_event)

        mapper.run(force: true)
        item.reload

        expect(item.primary_ledger).to eq(calculated_event.ledger)
        expect(item.primary_mapping.mapped_by).to be_nil
      end

      it "leaves a human's mapping alone when nothing can be calculated" do
        event = create(:event)
        Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: item, mapped_by: create(:user))

        allow(mapper).to receive(:calculate_card_grant).and_return(nil)
        allow(mapper).to receive(:calculate_event).and_return(nil)

        mapper.run(force: true)

        expect(item.reload.primary_ledger).to eq(event.ledger)
      end
    end

    context "when the item has an SVB sweep transaction" do
      let_it_be(:svb_sweeps) { create(:event, id: EventMappingEngine::EventIds::SVB_SWEEPS) }

      [
        "TF TO ICS SWP",
        "TF FRM ICS SWP",
        "COLUMN*THE HACK HCB-SWEEP 250108"
      ].each do |memo|
        it "maps a transaction with memo #{memo.inspect} to the SVB sweeps event" do
          create(:canonical_transaction, memo:, ledger_item: item)

          mapper.run
          item.reload

          expect(item.primary_ledger.event).to eq(svb_sweeps)
        end
      end
    end

    context "when the item has a Stripe top-up transaction" do
      let_it_be(:hack_club_bank) { create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK) }
      let_it_be(:noevent) { create(:event, id: EventMappingEngine::EventIds::NOEVENT) }

      # A fee reimbursement group's item stays on Hack Club Bank's ledger once
      # its top-ups' bank debits are on it; other Stripe top-ups go to NOEVENT.
      it "maps a fee reimbursement top-up to Hack Club Bank" do
        group = create(:fee_reimbursement_group)
        group_item = group.ledger_item
        create(:canonical_transaction, memo: "STRIPE Stripe Top HCB-#{group.local_hcb_code.short_code}", ledger_item: group_item)

        described_class.new(ledger_item: group_item).run
        group_item.reload

        expect(group_item.primary_ledger.event).to eq(hack_club_bank)
      end

      it "maps an Issuing balance top-up to NOEVENT" do
        create(:canonical_transaction, memo: "STRIPE Stripe Top-up", ledger_item: item)

        mapper.run
        item.reload

        expect(item.primary_ledger.event).to eq(noevent)
      end
    end
  end

  describe "#suggested_owner" do
    it "returns the calculated event without mapping anything" do
      event = create(:event)
      allow(mapper).to receive(:calculate_card_grant).and_return(nil)
      allow(mapper).to receive(:calculate_event).and_return(event)

      expect(mapper.suggested_owner).to eq(event)
      expect(item.reload.primary_ledger).to be_nil
    end

    it "prefers a card grant over an event" do
      funded_event = create(:event, :with_positive_balance)
      card_grant = create(:card_grant, event: funded_event)
      allow(mapper).to receive(:calculate_card_grant).and_return(card_grant)

      expect(mapper.suggested_owner).to eq(card_grant)
    end

    it "returns nil when nothing can be calculated" do
      expect(mapper.suggested_owner).to be_nil
    end
  end
end
