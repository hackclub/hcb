# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::ReceiptsController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position, user:, event:)
  end

  before do
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
  end

  describe "#create" do
    it "attaches the receipt to the transaction's ledger item" do
      hcb_code = create(:canonical_pending_transaction, event:).local_hcb_code

      post(:create, params: {
             transaction_id: hcb_code.public_id,
             file: fixture_file_upload("receipt.png", "image/png"),
             format: :json
           })

      expect(response).to have_http_status(:created), response.body
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "api")
    end

    it "sends a receipt with no transaction to the receipt bin" do
      post(:create, params: { file: fixture_file_upload("receipt.png", "image/png"), format: :json })

      expect(response).to have_http_status(:created), response.body
      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
    end
  end

  describe "suggested transactions" do
    let(:receipt) { create_bin_receipt(user:) }

    def create_charge
      stripe_cardholder = user.stripe_cardholder || create(:stripe_cardholder, user:)
      stripe_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder:)
      raw_pending_stripe_transaction = create(
        :raw_pending_stripe_transaction, amount_cents: -10_00,
                                         stripe_transaction: { "card" => { "id" => stripe_card.stripe_id }, "approved" => true, "status" => "pending", "created" => Time.current.to_i, "merchant_data" => { "name" => "goBILDA", "category" => "bakeries" } }
      )
      create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents: -10_00, event:).local_hcb_code.reload
    end

    def suggest(hcb_code, distance: 1)
      SuggestedPairing.create!(receipt:, ledger_item: hcb_code.ledger_item, distance:)
    end

    def use_restricted_token(*scopes)
      token = create(:api_token, user:, scopes: ["restricted", *scopes])
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
    end

    describe "#index" do
      it "returns the closest suggestion for each receipt in the bin" do
        closest = create_charge
        suggest(create_charge, distance: 5)
        suggest(closest)

        get(:index, format: :json)

        expect(response).to have_http_status(:ok), response.body
        expect(response.parsed_body.sole).to include("id" => receipt.public_id, "suggested_transaction_id" => closest.public_id)
      end

      it "expands the suggested transaction" do
        charge = create_charge
        suggest(charge)

        get(:index, params: { expand: "suggested_transaction" }, format: :json)

        expect(response.parsed_body.sole["suggested_transaction"]).to include("id" => charge.public_id, "amount_cents" => charge.amount_cents)
        expect(response.parsed_body.sole).not_to have_key("suggested_transaction_id")
      end

      it "returns null without a suggestion" do
        receipt

        get(:index, format: :json)

        expect(response.parsed_body.sole.fetch("suggested_transaction_id")).to be_nil
      end

      it "needs ledgers:read to expand the transaction with a restricted token" do
        suggest(create_charge)

        use_restricted_token("receipts:read")
        get(:index, params: { expand: "suggested_transaction" }, format: :json)
        expect(response).to have_http_status(:forbidden)

        use_restricted_token("receipts:read", "ledgers:read")
        get(:index, params: { expand: "suggested_transaction" }, format: :json)
        expect(response).to have_http_status(:ok)
      end
    end

    describe "#update" do
      it "accepts the suggestion when attaching to the suggested transaction" do
        charge = create_charge
        pairing = suggest(charge)
        create_match_run(receipt:, llm: charge.ledger_item)

        patch(:update, params: { id: receipt.public_id, transaction_id: charge.public_id }, format: :json)

        expect(response).to have_http_status(:ok), response.body
        expect(receipt.reload.receiptable).to eq(charge.ledger_item)
        expect(pairing.reload).to be_accepted
        expect(match_events.sole.name).to eq("Receipt suggestion accepted")
      end

      it "attaches to a transaction that wasn't suggested" do
        charge = create_charge
        pairing = suggest(create_charge)
        create_match_run(receipt:, llm: charge.ledger_item)

        patch(:update, params: { id: receipt.public_id, transaction_id: charge.public_id }, format: :json)

        expect(response).to have_http_status(:ok), response.body
        expect(receipt.reload.receiptable).to eq(charge.ledger_item)
        expect(pairing.reload).to be_unreviewed
        expect(match_events.sole.name).to eq("Receipt manually linked")
      end

      it "doesn't move a receipt that is already on a transaction" do
        original = create_charge
        receipt.update!(receiptable: original.ledger_item)

        patch(:update, params: { id: receipt.public_id, transaction_id: create_charge.public_id }, format: :json)

        expect(response).to have_http_status(:forbidden)
        expect(receipt.reload.receiptable).to eq(original.ledger_item)
      end

      it "doesn't attach someone else's receipt" do
        other_receipt = create_bin_receipt(user: create(:user))

        patch(:update, params: { id: other_receipt.public_id, transaction_id: create_charge.public_id }, format: :json)

        expect(response).to have_http_status(:forbidden)
        expect(other_receipt.reload.receiptable).to be_nil
      end

      it "doesn't attach to a transaction the user can't add receipts to" do
        other_charge = create(:canonical_pending_transaction, event: create(:event)).local_hcb_code

        patch(:update, params: { id: receipt.public_id, transaction_id: other_charge.public_id }, format: :json)

        expect(response).to have_http_status(:forbidden)
        expect(receipt.reload.receiptable).to be_nil
      end

      it "needs receipts:write with a restricted token" do
        use_restricted_token("receipts:read")

        patch(:update, params: { id: receipt.public_id, transaction_id: create_charge.public_id }, format: :json)

        expect(response).to have_http_status(:forbidden)
        expect(receipt.reload.receiptable).to be_nil
      end
    end

    describe "#ignore_suggestion" do
      it "ignores the suggestion and returns the next one" do
        ignored = create_charge
        following = create_charge
        pairing = suggest(ignored)
        suggest(following, distance: 5)

        post(:ignore_suggestion, params: { id: receipt.public_id, transaction_id: ignored.public_id }, format: :json)

        expect(response).to have_http_status(:ok), response.body
        expect(pairing.reload).to be_ignored
        expect(response.parsed_body["suggested_transaction_id"]).to eq(following.public_id)
      end

      it "returns 404 for a transaction that wasn't suggested" do
        post(:ignore_suggestion, params: { id: receipt.public_id, transaction_id: create_charge.public_id }, format: :json)

        expect(response).to have_http_status(:not_found)
      end

      it "doesn't ignore suggestions for someone else's receipt" do
        charge = create_charge
        other_receipt = create_bin_receipt(user: create(:user))
        pairing = SuggestedPairing.create!(receipt: other_receipt, ledger_item: charge.ledger_item, distance: 1)

        post(:ignore_suggestion, params: { id: other_receipt.public_id, transaction_id: charge.public_id }, format: :json)

        expect(response).to have_http_status(:forbidden)
        expect(pairing.reload).to be_unreviewed
      end
    end
  end
end
