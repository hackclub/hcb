# frozen_string_literal: true

require "rails_helper"

RSpec.describe HasEventLedger do
  include TransferSupport

  let(:event) { create(:event, :with_positive_balance) }

  Maintenance::BackfillTransferLedgersTask::MODELS.each do |model|
    context "on #{model}" do
      it "writes the event's ledger" do
        transfer = create_transfer(model, event:).reload

        expect(transfer.ledger).to eq(event.ledger)
      end

      # Validation rather than a save, since a transfer's payment recipient
      # can't move to another organization.
      it "rewrites the ledger when the event changes" do
        transfer = create_transfer(model, event:)
        new_event = create(:event)

        transfer.event = new_event
        transfer.validate

        expect(transfer.ledger).to eq(new_event.ledger)
      end
    end
  end
end
