# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillTransferLedgersTask do
  include TransferSupport

  let(:event) { create(:event, :with_positive_balance) }

  def task_for(model)
    described_class.new.tap { |task| task.model = model }
  end

  def backfill(model)
    task = task_for(model)
    task.collection.find_each { |transfer| task.process(transfer) }
  end

  it "rejects models it doesn't backfill" do
    expect(task_for("Disbursement")).not_to be_valid
  end

  described_class::MODELS.each do |model|
    context "on #{model}" do
      it "collects only transfers missing a ledger" do
        missing = create_transfer(model, event:).tap { |t| t.update_columns(ledger_id: nil) }
        filled = create_transfer(model, event:)

        ids = task_for(model).collection.ids

        expect(ids).to include(missing.id)
        expect(ids).not_to include(filled.id)
      end

      it "fills the event's ledger" do
        transfer = create_transfer(model, event:).tap { |t| t.update_columns(ledger_id: nil) }

        backfill(model)

        expect(transfer.reload.ledger).to eq(event.ledger)
      end
    end
  end
end
