# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Column Webhook", type: :request do
  let(:webhook_secret) { "test_column_webhook_secret" }
  let(:payload) { { type: "ach.incoming_transfer.settled", data: { id: "acht_test", account_number_id: "acno_test", amount: 1000 } }.to_json }

  around do |example|
    original = ENV["COLUMN__SANDBOX__WEBHOOK_SECRET"]
    ENV["COLUMN__SANDBOX__WEBHOOK_SECRET"] = webhook_secret
    example.run
  ensure
    ENV["COLUMN__SANDBOX__WEBHOOK_SECRET"] = original
  end

  def column_signature(body)
    OpenSSL::HMAC.hexdigest("SHA256", webhook_secret, body)
  end

  describe "POST /webhooks/column" do
    context "with a valid Column signature" do
      it "returns 200" do
        post "/webhooks/column",
             params: payload,
             headers: { "Column-Signature" => column_signature(payload), "Content-Type" => "application/json" }

        expect(response).to have_http_status(:ok)
      end
    end

    context "with an invalid Column signature" do
      it "returns 400 and does not process the webhook" do
        expect(Column::WebhooksController.method_defined?(:webhook)).to be(true)
        expect_any_instance_of(Column::WebhooksController).not_to receive(:webhook)

        post "/webhooks/column",
             params: payload,
             headers: { "Column-Signature" => "invalidsignature", "Content-Type" => "application/json" }

        expect(response).to have_http_status(:bad_request)
      end
    end

    context "with no Column signature" do
      it "returns 400 and does not process the webhook" do
        expect(Column::WebhooksController.method_defined?(:webhook)).to be(true)
        expect_any_instance_of(Column::WebhooksController).not_to receive(:webhook)

        post "/webhooks/column",
             params: payload,
             headers: { "Content-Type" => "application/json" }

        expect(response).to have_http_status(:bad_request)
      end
    end

    describe "an outgoing ACH transfer that didn't go through" do
      let(:data) { { id: "acht_test", amount: 100_000_00, type: "DEBIT", is_incoming: false, company_entry_description: "HCB-SWEEP", return_details: [{ description: "Stop payment (trace #: 123)" }] } }

      before { allow(Rails.error).to receive(:unexpected) }

      def deliver(type, data)
        body = { type:, data: }.to_json
        post "/webhooks/column", params: body, headers: { "Column-Signature" => column_signature(body), "Content-Type" => "application/json" }
      end

      it "alerts when a sweep is returned" do
        deliver("ach.outgoing_transfer.returned", data)

        expect(Rails.error).to have_received(:unexpected).with("Column::SweepJob transfer acht_test ($100,000.00 DEBIT) was returned (Stop payment)")
      end

      it "alerts when a sweep is returned without details" do
        deliver("ach.outgoing_transfer.returned", data.except(:return_details))

        expect(Rails.error).to have_received(:unexpected).with(/was returned \(no reason given\)/)
      end

      it "alerts when a sweep is canceled" do
        deliver("ach.outgoing_transfer.canceled", data)

        expect(Rails.error).to have_received(:unexpected).with("Column::SweepJob transfer acht_test ($100,000.00 DEBIT) was canceled")
      end

      it "doesn't alert for other transfers" do
        deliver("ach.outgoing_transfer.returned", data.merge(company_entry_description: "PAYOUT"))

        expect(Rails.error).not_to have_received(:unexpected)
      end

      %w[returned canceled].each do |outcome|
        it "marks an ACH transfer as failed when it's #{outcome}, even if it's labeled like a sweep" do
          ach_transfer = create(:ach_transfer, event: create(:event, :with_positive_balance), aasm_state: :in_transit, column_id: "acht_test")

          deliver("ach.outgoing_transfer.#{outcome}", data)

          expect(ach_transfer.reload).to be_failed
          expect(Rails.error).not_to have_received(:unexpected)
        end
      end
    end
  end
end
