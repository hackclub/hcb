# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalTransactionService::SetEvent do
  let_it_be(:event) { create(:event) }
  let_it_be(:user) { create(:user) }

  context "when a canonical_transaction has a canonical_event_mapping" do
    let(:canonical_event_mapping) { create(:canonical_event_mapping, event:) }
    let(:canonical_transaction) { canonical_event_mapping.canonical_transaction }

    it "deletes the old mapping" do
      described_class.new(canonical_transaction_id: canonical_transaction.id,
                          event_id: event.id,
                          user:).run

      expect(CanonicalEventMapping.exists?(id: canonical_event_mapping.id)).to eq(false)
    end

    it "creates a new mapping" do
      described_class.new(canonical_transaction_id: canonical_transaction.id,
                          event_id: event.id,
                          user:).run

      canonical_transaction.reload
      expect(canonical_transaction.canonical_event_mapping.event).to eq(event)
    end

    it "moves the HCB code to the new event" do
      other_event = create(:event)
      hcb_code = canonical_transaction.local_hcb_code
      expect(hcb_code.event_id).to eq(event.id)

      described_class.new(canonical_transaction_id: canonical_transaction.id,
                          event_id: other_event.id,
                          user:).run

      expect(hcb_code.reload.event_id).to eq(other_event.id)
    end

    context "on a subledger" do
      let_it_be(:subledger) { create(:subledger, event:) }
      let(:canonical_event_mapping) { create(:canonical_event_mapping, event:, subledger:) }

      it "clears the HCB code's event and subledger when unmapping" do
        hcb_code = canonical_transaction.local_hcb_code
        expect(hcb_code).to have_attributes(event_id: event.id, subledger_id: subledger.id)

        described_class.new(canonical_transaction_id: canonical_transaction.id,
                            event_id: nil,
                            user:).run

        expect(hcb_code.reload).to have_attributes(event_id: nil, subledger_id: nil)
      end
    end
  end
end
