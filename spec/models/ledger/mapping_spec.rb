# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Mapping, type: :model do
  describe "associations" do
    it "belongs to ledger" do
      mapping = Ledger::Mapping.new
      expect(mapping).to respond_to(:ledger)
    end

    it "belongs to ledger_item" do
      mapping = Ledger::Mapping.new
      expect(mapping).to respond_to(:ledger_item)
    end

    it "belongs to mapped_by" do
      mapping = Ledger::Mapping.new
      expect(mapping).to respond_to(:mapped_by)
    end

    it "mapped_by is optional" do
      ledger = ::Ledger.new(primary: false)
      ledger.save(validate: false)

      mapping = Ledger::Mapping.new(
        ledger: ledger,
        ledger_item: create(:ledger_item),
        on_primary_ledger: false
        # Note: No mapped_by set
      )

      expect(mapping).to be_valid
      expect(mapping.mapped_by).to be_nil
    end
  end

  describe "on_primary_ledger matches ledger.primary" do
    let_it_be(:user) { create(:user) }
    let_it_be(:ledger_item) { create(:ledger_item) }

    context "when on_primary_ledger is true" do
      it "is valid if ledger.primary is true" do
        ledger = create(:event).ledger

        mapping = Ledger::Mapping.new(
          ledger: ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )
        expect(mapping).to be_valid
      end

      it "is not valid if ledger.primary is false" do
        ledger = ::Ledger.new(primary: false)
        ledger.save(validate: false)

        mapping = Ledger::Mapping.new(
          ledger: ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )
        expect(mapping).not_to be_valid
        expect(mapping.errors[:on_primary_ledger]).to include("must match ledger's primary status")
      end
    end

    context "when on_primary_ledger is false" do
      it "is valid if ledger.primary is false" do
        ledger = ::Ledger.new(primary: false)
        ledger.save(validate: false)

        mapping = Ledger::Mapping.new(
          ledger: ledger,
          ledger_item: ledger_item,
          on_primary_ledger: false,
          mapped_by: user
        )
        expect(mapping).to be_valid
      end

      it "is not valid if ledger.primary is true" do
        ledger = create(:event).ledger

        mapping = Ledger::Mapping.new(
          ledger: ledger,
          ledger_item: ledger_item,
          on_primary_ledger: false,
          mapped_by: user
        )
        expect(mapping).not_to be_valid
        expect(mapping.errors[:on_primary_ledger]).to include("must match ledger's primary status")
      end
    end
  end

  describe "ledger_item uniqueness per ledger" do
    let_it_be(:user) { create(:user) }
    let_it_be(:primary_ledger) do
      create(:event).ledger
    end
    let!(:non_primary_ledger) do
      l = ::Ledger.new(primary: false)
      l.save(validate: false)
      l
    end
    let_it_be(:ledger_item) { create(:ledger_item) }

    context "when on_primary_ledger is true" do
      it "allows first mapping of a ledger_item on primary ledger" do
        mapping = Ledger::Mapping.new(
          ledger: primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )
        expect(mapping).to be_valid
      end

      it "does not allow duplicate ledger_item_id on primary ledger" do
        # Create first mapping
        Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )

        # Try to create second mapping with same ledger_item on primary
        mapping2 = Ledger::Mapping.new(
          ledger: primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )

        expect(mapping2).not_to be_valid
        expect(mapping2.errors[:ledger_item_id]).to include("is already mapped on a primary ledger")
      end
    end

    context "when on_primary_ledger is false" do
      it "does not allow multiple mappings of same ledger_item to the same ledger" do
        # Create first mapping on non-primary
        Ledger::Mapping.create!(
          ledger: non_primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: false,
          mapped_by: user
        )

        # Try to create second mapping with same ledger_item to the same ledger
        mapping2 = Ledger::Mapping.new(
          ledger: non_primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: false,
          mapped_by: user
        )

        expect(mapping2).not_to be_valid
        expect(mapping2.errors[:ledger_item_id]).to include("is already mapped to this ledger")
      end

      it "allows mapping on non-primary even if already mapped on primary" do
        # Create mapping on primary
        Ledger::Mapping.create!(
          ledger: primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )

        # Create mapping on non-primary with same ledger_item
        mapping2 = Ledger::Mapping.new(
          ledger: non_primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: false,
          mapped_by: user
        )

        expect(mapping2).to be_valid
      end
    end
  end

  describe "database constraint" do
    let_it_be(:user) { create(:user) }
    let_it_be(:primary_ledger) do
      create(:event).ledger
    end
    let!(:non_primary_ledger) do
      l = ::Ledger.new(primary: false)
      l.save(validate: false)
      l
    end
    let_it_be(:ledger_item) { create(:ledger_item) }

    it "enforces uniqueness at database level for primary ledger mappings" do
      # Create first mapping
      Ledger::Mapping.create!(
        ledger: primary_ledger,
        ledger_item: ledger_item,
        on_primary_ledger: true,
        mapped_by: user
      )

      # Try to create duplicate with validation bypassed
      expect {
        mapping2 = Ledger::Mapping.new(
          ledger: primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: true,
          mapped_by: user
        )
        mapping2.save(validate: false)
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "enforces uniqueness per ledger at database level" do
      # Create first mapping on non-primary
      Ledger::Mapping.create!(
        ledger: non_primary_ledger,
        ledger_item: ledger_item,
        on_primary_ledger: false,
        mapped_by: user
      )

      # Try to create duplicate with validation bypassed - should fail at DB level
      expect {
        mapping2 = Ledger::Mapping.new(
          ledger: non_primary_ledger,
          ledger_item: ledger_item,
          on_primary_ledger: false,
          mapped_by: user
        )
        mapping2.save(validate: false)
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "enforces on_primary_ledger matches ledger.primary at database level" do
      # Try to create mapping with mismatched on_primary_ledger
      expect {
        mapping = Ledger::Mapping.new(
          ledger: primary_ledger,
          ledger_item: create(:ledger_item),
          on_primary_ledger: false # Mismatch! ledger.primary is true
        )
        mapping.save(validate: false) # Bypass application validation
      }.to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it "enforces on_primary_ledger matches ledger.primary (inverse case)" do
      # Try to create mapping with mismatched on_primary_ledger (opposite direction)
      expect {
        mapping = Ledger::Mapping.new(
          ledger: non_primary_ledger,
          ledger_item: create(:ledger_item),
          on_primary_ledger: true # Mismatch! ledger.primary is false
        )
        mapping.save(validate: false) # Bypass application validation
      }.to raise_error(ActiveRecord::InvalidForeignKey)
    end
  end

  describe ".map_primary!" do
    let_it_be(:user) { create(:user) }
    let_it_be(:ledger_item) { create(:ledger_item) }
    let_it_be(:primary_ledger) { create(:event).ledger }

    it "creates a primary mapping when none exists" do
      mapping = nil
      expect {
        mapping = Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)
      }.to change { Ledger::Mapping.count }.by(1)

      expect(mapping).to be_persisted
      expect(mapping.on_primary_ledger).to be true
      expect(mapping.ledger).to eq(primary_ledger)
      expect(mapping.mapped_by).to eq(user)
    end

    it "stores no mapped_by when mapped by the system" do
      mapping = Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: Ledger::Mapper::SYSTEM)

      expect(mapping.mapped_by).to be_nil
      expect(mapping.mapped_by_human?).to be false
    end

    it "raises when mapped_by is nil" do
      expect {
        Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: nil)
      }.to raise_error(ArgumentError)
    end

    it "reuses the existing primary mapping when remapping to another ledger" do
      original = Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)

      other_ledger = create(:event).ledger
      remapped = nil
      expect {
        remapped = Ledger::Mapping.map_primary!(ledger: other_ledger, ledger_item:, mapped_by: user)
      }.not_to(change { Ledger::Mapping.count })

      expect(remapped.id).to eq(original.id)
      expect(remapped.ledger).to eq(other_ledger)
    end

    it "does not reuse an existing non-primary mapping for the same item" do
      non_primary_ledger = create(:ledger)
      non_primary = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: user)

      mapping = nil
      expect {
        mapping = Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)
      }.to change { Ledger::Mapping.count }.by(1)

      expect(mapping.id).not_to eq(non_primary.id)
      non_primary.reload
      expect(non_primary.on_primary_ledger).to be false
      expect(non_primary.ledger).to eq(non_primary_ledger)
    end

    it "removes the primary mapping when a person maps onto no ledger" do
      Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)

      expect {
        Ledger::Mapping.map_primary!(ledger: nil, ledger_item:, mapped_by: user)
      }.to change { Ledger::Mapping.count }.by(-1)

      expect(ledger_item.reload.primary_mapping).to be_nil
    end

    it "does nothing when a person maps an unmapped item onto no ledger" do
      expect {
        expect(Ledger::Mapping.map_primary!(ledger: nil, ledger_item:, mapped_by: user)).to be_nil
      }.not_to(change { Ledger::Mapping.count })
    end

    it "refuses to map onto a non-primary ledger" do
      expect {
        Ledger::Mapping.map_primary!(ledger: create(:ledger), ledger_item:, mapped_by: user)
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "drops tags outside the new event when remapped to another org" do
      original_event = primary_ledger.event
      other_event = create(:event)
      Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)

      stale = original_event.tags.create!(label: "Stale", emoji: "🍕", color: "red")
      valid = other_event.tags.create!(label: "Valid", emoji: "🎉", color: "green")
      Ledger::Item::Tag.create!(ledger_item:, tag: stale)
      Ledger::Item::Tag.create!(ledger_item:, tag: valid)

      Ledger::Mapping.map_primary!(ledger: other_event.ledger, ledger_item:, mapped_by: user)

      expect(ledger_item.reload.tags).to contain_exactly(valid)
    end

    it "keeps tags when re-mapped to the same ledger" do
      Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)
      tag = primary_ledger.event.tags.create!(label: "Keep", emoji: "🍕", color: "blue")
      Ledger::Item::Tag.create!(ledger_item:, tag:)

      Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)

      expect(ledger_item.reload.tags).to contain_exactly(tag)
    end
  end

  describe ".map_non_primary!" do
    let_it_be(:user) { create(:user) }
    let_it_be(:ledger_item) { create(:ledger_item) }
    let_it_be(:non_primary_ledger) { create(:ledger) }

    it "creates a non-primary mapping" do
      mapping = nil
      expect {
        mapping = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: user)
      }.to change { Ledger::Mapping.count }.by(1)

      expect(mapping).to be_persisted
      expect(mapping.on_primary_ledger).to be false
      expect(mapping.ledger).to eq(non_primary_ledger)
      expect(mapping.mapped_by).to eq(user)
    end

    it "stores no mapped_by when mapped by the system" do
      mapping = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: Ledger::Mapper::SYSTEM)

      expect(mapping.mapped_by).to be_nil
    end

    it "raises when mapped_by is nil" do
      expect {
        Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: nil)
      }.to raise_error(ArgumentError)
    end

    it "is idempotent" do
      original = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: user)

      repeated = nil
      expect {
        repeated = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: user)
      }.not_to(change { Ledger::Mapping.count })

      expect(repeated.id).to eq(original.id)
    end

    it "does not reuse or modify the item's primary mapping" do
      primary_ledger = create(:event).ledger
      primary = Ledger::Mapping.map_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)

      mapping = nil
      expect {
        mapping = Ledger::Mapping.map_non_primary!(ledger: non_primary_ledger, ledger_item:, mapped_by: user)
      }.to change { Ledger::Mapping.count }.by(1)

      expect(mapping.id).not_to eq(primary.id)
      primary.reload
      expect(primary.on_primary_ledger).to be true
      expect(primary.ledger).to eq(primary_ledger)
    end

    it "refuses to map onto a primary ledger" do
      primary_ledger = create(:event).ledger

      expect {
        Ledger::Mapping.map_non_primary!(ledger: primary_ledger, ledger_item:, mapped_by: user)
      }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe "mapped_by scopes" do
    let_it_be(:user) { create(:user) }

    it "separates human and system mappings" do
      human = Ledger::Mapping.map_primary!(ledger: create(:event).ledger, ledger_item: create(:ledger_item), mapped_by: user)
      system = Ledger::Mapping.map_primary!(ledger: create(:event).ledger, ledger_item: create(:ledger_item), mapped_by: Ledger::Mapper::SYSTEM)

      expect(Ledger::Mapping.mapped_by_human).to contain_exactly(human)
      expect(Ledger::Mapping.mapped_by_system).to contain_exactly(system)
    end
  end

  describe "broadcasting to ledgers" do
    let(:user) { create(:user) }
    let(:ledger_item) { create(:ledger_item) }
    let(:ledger) { create(:event).ledger }

    def items_stream(ledger) = "#{ledger.to_gid_param}:items"

    def refresh_of(item) = a_string_including('action="refresh_ledger_items"', %(item="#{item.hashid}"))

    it "tells the ledger an item joins" do
      expect { Ledger::Mapping.map_primary!(ledger:, ledger_item:, mapped_by: user) }
        .to have_broadcasted_to(items_stream(ledger)).with(refresh_of(ledger_item)).at_least(:once)
    end

    it "tells the ledger an item leaves" do
      mapping = Ledger::Mapping.map_primary!(ledger:, ledger_item:, mapped_by: user)

      expect { mapping.destroy! }.to have_broadcasted_to(items_stream(ledger)).with(refresh_of(ledger_item))
    end

    # map_primary! moves the item by changing the mapping's ledger_id, and the
    # item's own broadcast only reaches the ledger it's on now
    it "tells both ledgers when an item moves between them" do
      Ledger::Mapping.map_primary!(ledger:, ledger_item:, mapped_by: user)
      other_ledger = create(:event).ledger

      expect { Ledger::Mapping.map_primary!(ledger: other_ledger, ledger_item:, mapped_by: user) }
        .to have_broadcasted_to(items_stream(ledger)).with(refresh_of(ledger_item))
        .and have_broadcasted_to(items_stream(other_ledger)).with(refresh_of(ledger_item)).at_least(:once)
    end

    it "tells the ledger when an item is pinned" do
      mapping = Ledger::Mapping.map_primary!(ledger:, ledger_item:, mapped_by: user)
      # Only an item with transactions can be pinned (Ledger::Item#pinnable?)
      ledger_item.update_columns(ct_count: 1)

      expect { mapping.update!(pinned_at: Time.current) }.to have_broadcasted_to(items_stream(ledger)).with(refresh_of(ledger_item)).at_least(:once)
    end
  end
end
