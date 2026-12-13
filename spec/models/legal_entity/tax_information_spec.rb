# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntity::TaxInformation, type: :model do
  # Every public tax reader answers from #tax_entity. Changing this list is a
  # deliberate decision about what a linked managed entity reads from the entity
  # it's linked to.
  delegated_readers = %i[
    tax_forms
    latest_tax_form
    latest_completed_tax_form
    latest_usable_tax_form
    mismatched_tax_form
    entity_type_mismatched_tax_form
    requires_tax_verification?
    electronic_consent
    electronic_consent_at
  ].freeze

  let(:user) { create(:user) }
  let(:target) { user.personal_legal_entity }
  let(:event) { create(:event) }
  let(:managed) { create(:legal_entity, :business, managing_event: event, name: "Orpheus") }

  before do
    create(:payee, event:, legal_entity: managed, email: user.email)
  end

  it "pins the readers that delegate" do
    expect(LegalEntity::TaxInformation::TAX_READERS).to match_array(delegated_readers)
  end

  it "keeps every own_* reader private" do
    own_readers = delegated_readers.map { |reader| :"own_#{reader}" }

    expect(LegalEntity.private_method_defined?(:own_tax_forms)).to be(true)
    expect(own_readers.select { |own| LegalEntity.public_method_defined?(own) }).to be_empty
  end

  delegated_readers.each do |reader|
    describe "##{reader}" do
      it "answers from the linked entity once linked" do
        managed.link_tax_legal_entity!(target)
        sentinel = Object.new
        allow(managed.tax_legal_entity).to receive(:"own_#{reader}").and_return(sentinel)

        expect(managed.public_send(reader)).to be(sentinel)
      end

      it "answers from the entity itself when it isn't linked" do
        sentinel = Object.new
        allow(managed).to receive(:"own_#{reader}").and_return(sentinel)

        expect(managed.public_send(reader)).to be(sentinel)
      end
    end
  end

  context "when a managed entity is linked" do
    before { managed.link_tax_legal_entity!(target) }

    it "reads the linked entity's forms, not its own" do
      own = build(:tax_form, :sent, legal_entity: managed)
      own.save!(validate: false)
      linked = create(:tax_form, legal_entity: target)

      expect(managed.reload.tax_forms).to contain_exactly(linked)
      expect(managed.latest_tax_form).to eq(linked)
    end

    it "reads and records electronic consent on the linked entity" do
      managed.update_columns(electronic_consent: false)

      expect(managed.reload.electronic_consent).to be_nil

      managed.record_electronic_consent!(true)

      expect(target.reload.electronic_consent).to be(true)
      expect(managed.reload.electronic_consent).to be(true)
      expect(managed[:electronic_consent]).to be(false)
    end

    it "preloads the linked entity's latest form" do
      form = create(:tax_form, legal_entity: target)

      le = LegalEntity.includes(:own_latest_tax_form, tax_legal_entity: :own_latest_tax_form).find(managed.id)

      expect(le.tax_legal_entity.association(:own_latest_tax_form)).to be_loaded
      expect(le.latest_tax_form).to eq(form)
    end
  end
end
