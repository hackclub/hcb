# frozen_string_literal: true

require "rails_helper"

# What the web form and the v4 API share is covered by their controller specs.
RSpec.describe PaymentService::Create do
  let(:event) { create(:event, :with_positive_balance) }
  let(:legal_entity) { create(:legal_entity, :person, managing_event: event) }
  let(:payee) { create(:payee, event:, legal_entity:) }
  let(:payment) { build(:payment, payee:, amount_cents: 10_00) }
  let(:file) { Rack::Test::UploadedFile.new(file_fixture("receipt.png"), "image/png") }
  let(:ach) { LegalEntity::PayoutMethod::AchTransfer.name }

  before { allow(PaymentMailer).to receive(:with).and_return(double.as_null_object) }

  def run(**) = described_class.new(payment:, files: [file], upload_method: :api, **).run!

  context "when the managed payee already has a payout method" do
    let!(:saved) { create(:legal_entity_payout_method_ach, legal_entity:, default: true) }

    it "keeps it when the form sends its masked values back" do
      run(payout_method_type: ach, payout_method_attrs: { account_number: "•••••6789", routing_number: "021000021" })

      expect(payment).to be_persisted
      expect(legal_entity.payout_methods.sole).to eq(saved)
    end

    it "replaces it with new details" do
      run(payout_method_type: ach, payout_method_attrs: { account_number: "987654321", routing_number: "021000021" })

      expect(legal_entity.reload.default_payout_method.details.account_number).to eq("987654321")
    end
  end

  it "never saves payout details for a payee who enters their own" do
    payee.update!(legal_entity: nil)
    payee.update!(legal_entity: create(:legal_entity))

    expect { run(payout_method_type: ach, payout_method_attrs: { account_number: "987654321", routing_number: "021000021" }) }
      .not_to change(LegalEntity::PayoutMethod, :count)
    expect(payment).to be_persisted
  end

  it "saves nothing when the receipt can't be" do
    allow(Receipt).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

    expect { run(payout_method_type: ach, payout_method_attrs: { account_number: "987654321", routing_number: "021000021" }) }
      .to raise_error(ActiveRecord::RecordInvalid)

    expect(Payment.count).to eq(0)
    expect(legal_entity.reload.default_payout_method).to be_nil
    expect(PaymentMailer).not_to have_received(:with)
  end
end
