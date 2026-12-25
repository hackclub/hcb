# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::TransactionsController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position, user:, event:)
  end

  before do
    request.headers["Authorization"] = "Bearer #{create(:api_token, user:).plaintext_token}"
  end

  def create_transaction(amount_cents: -1234, memo: "Test transaction")
    ct = create(:canonical_transaction, amount_cents:, memo:, date: Date.current)
    create(:canonical_event_mapping, event:, canonical_transaction: ct)
    hcb_code = ct.reload.local_hcb_code

    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)

    hcb_code
  end

  # A card authorization as the Stripe webhook imports it, on a card that
  # belongs to the event. It stays pending until it's declined or captured.
  def create_card_authorization(approved: true, status: "pending", stripe_card: create(:stripe_card, :with_stripe_id, event:))
    raw_pending_stripe_transaction = create(
      :raw_pending_stripe_transaction, amount_cents: -45_00, date_posted: Date.current,
      stripe_transaction: {
        "card"                 => { "id" => stripe_card.stripe_id },
        "approved"             => approved,
        "status"               => status,
        "created"              => Time.current.to_i,
        "authorization_method" => "online",
        "merchant_data"        => { "name" => "goBILDA", "category" => "bakeries" }
      }
    )
    cpt = PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction:).run
    PendingEventMappingEngine::Map::Single::Stripe.new(canonical_pending_transaction: cpt).run
    cpt
  end

  # Keys and value types only; values may legitimately differ between engines.
  def shape(node)
    case node
    when Hash then node.transform_values { |value| shape(value) }
    when Array then node.map { |value| shape(value) }
    when true, false then :boolean
    else node.class.name
    end
  end

  def with_engine(enabled)
    enabled ? Flipper.enable(described_class::LEDGER_ENGINE_FLAG, user) : Flipper.disable(described_class::LEDGER_ENGINE_FLAG)
    yield
    response.parsed_body
  end

  describe "#index" do
    before { create_transaction }

    it "returns the same structure from both engines, plus ledger_item_id" do
      legacy = with_engine(false) { get :index, params: { id: event.public_id }, format: :json }
      ledger = with_engine(true) { get :index, params: { id: event.public_id }, format: :json }

      expect(ledger.except("data")).to eq(legacy.except("data"))
      expect(legacy["data"].first["ledger_item_id"]).to be_nil
      expect(Ledger::Item.find_by_public_id(ledger["data"].first["ledger_item_id"])).to be_present

      legacy_shape = shape(legacy["data"].first).except("ledger_item_id")
      ledger_shape = shape(ledger["data"].first).except("ledger_item_id")
      expect(ledger_shape).to eq(legacy_shape)
      expect(ledger["data"].map { |tx| tx["id"] }).to eq(legacy["data"].map { |tx| tx["id"] })
    end

    it "paginates the ledger engine with HcbCode cursors" do
      2.times { |i| create_transaction(memo: "Another #{i}") }
      Flipper.enable(described_class::LEDGER_ENGINE_FLAG, user)

      get :index, params: { id: event.public_id }, format: :json
      all_ids = response.parsed_body["data"].map { |tx| tx["id"] }
      expect(all_ids.size).to eq(3)

      paged_ids = []
      after = nil
      loop do
        get :index, params: { id: event.public_id, limit: 1, after: }.compact, format: :json
        body = response.parsed_body
        expect(body["total_count"]).to eq(3)
        paged_ids << body["data"].sole["id"]
        break unless body["has_more"]

        after = paged_ids.last
      end

      expect(paged_ids).to eq(all_ids)
    end
  end

  describe "#missing_receipt" do
    it "lists the user's card charges missing a receipt" do
      stripe_cardholder = user.stripe_cardholder || create(:stripe_cardholder, user:)
      stripe_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder:)
      charge = create_card_authorization(stripe_card:)
      receipted = create_card_authorization(stripe_card:)
      receipt = Receipt.new(receiptable: receipted.ledger_item, user:, upload_method: :api)
      receipt.file.attach(io: File.open(file_fixture("receipt.png")), filename: "receipt.png", content_type: "image/png")
      receipt.save!

      get :missing_receipt, format: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"].map { |tx| tx["id"] }).to eq([charge.local_hcb_code.public_id])
      expect(response.parsed_body["data"].first["missing_receipt"]).to be(true)
    end
  end

  describe "#show" do
    it "returns the same structure from both engines, plus ledger_item_id" do
      hcb_code = create_transaction

      legacy = with_engine(false) { get :show, params: { id: hcb_code.public_id }, format: :json }
      ledger = with_engine(true) { get :show, params: { id: hcb_code.public_id }, format: :json }

      expect(legacy).to have_key("ledger_item_id")
      expect(legacy["ledger_item_id"]).to be_nil
      expect(ledger["ledger_item_id"]).to eq(hcb_code.ledger_item.public_id)
      expect(shape(ledger).except("ledger_item_id")).to eq(shape(legacy).except("ledger_item_id"))
    end

    it "answers 404 when the transaction isn't on the org in the URL" do
      get :show, params: { event_id: create(:event).public_id, id: create_transaction.public_id }, format: :json

      expect(response).to have_http_status(:not_found)
    end

    context "when the transaction didn't go through" do
      def show_on_both_engines(hcb_code)
        fields = %w[pending declined reversed]
        legacy = with_engine(false) { get :show, params: { id: hcb_code.public_id }, format: :json }
        ledger = with_engine(true) { get :show, params: { id: hcb_code.public_id }, format: :json }

        expect(ledger["ledger_item_id"]).to eq(hcb_code.ledger_item.public_id)
        [legacy.slice(*fields), ledger.slice(*fields)]
      end

      it "reports a card authorization the merchant reversed as declined and reversed" do
        cpt = create_card_authorization(status: "reversed")
        cpt.decline!
        hcb_code = cpt.local_hcb_code
        expect(hcb_code.ledger_item).to be_released

        legacy, ledger = show_on_both_engines(hcb_code)

        expect(ledger).to eq("pending" => false, "declined" => true, "reversed" => true)
        expect(ledger).to eq(legacy)
      end

      it "reports a declined card authorization as declined" do
        cpt = create_card_authorization(approved: false, status: "closed")
        cpt.decline!
        hcb_code = cpt.local_hcb_code
        expect(hcb_code.ledger_item).to be_declined

        legacy, ledger = show_on_both_engines(hcb_code)

        expect(ledger).to eq("pending" => false, "declined" => true, "reversed" => false)
        expect(ledger).to eq(legacy)
      end
    end
  end

  describe "repayments" do
    let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza") }
    let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Venmo from Sam") }

    def mark_repayment
      RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: user).run
    end

    it "shows what repaid an expense" do
      mark_repayment

      get :show, params: { id: expense.local_hcb_code.public_id }, as: :json

      expect(response.parsed_body["repayment"]).to eq(
        "repaid_by"             => [{ "id" => income.local_hcb_code.public_id, "ledger_item_id" => income.ledger_item.public_id, "transfer" => false, "amount_cents" => 100_00 }],
        "repays"                => [],
        "unrepaid_amount_cents" => 0
      )
    end

    it "shows what income repays" do
      mark_repayment

      get :show, params: { id: income.local_hcb_code.public_id }, as: :json

      expect(response.parsed_body["repayment"]["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "transfer" => false, "amount_cents" => 100_00 }])
    end

    it "is left out for transactions that aren't part of a repayment" do
      get :show, params: { id: expense.local_hcb_code.public_id }, as: :json

      expect(response.parsed_body).not_to have_key("repayment")
    end

    it "hides the other side when it's in an organization the user can't see" do
      elsewhere = create(:canonical_transaction, event: create(:event, is_public: false), amount_cents: 100_00)
      # Money in on another ledger can't be marked, so skip the checks to stand in for a link the user can't see.
      repayment = Repayment.new(repaying_ledger_item: elsewhere.ledger_item.reload, repaid_ledger_item: expense.ledger_item.reload, amount_cents: 100_00)
      repayment.save!(validate: false)

      get :show, params: { id: expense.local_hcb_code.public_id }, as: :json

      expect(response.parsed_body["repayment"]["repaid_by"]).to eq([{ "id" => nil, "ledger_item_id" => nil, "transfer" => false, "amount_cents" => 100_00 }])
    end

    [false, true].each do |ledger_engine|
      it "is included in the transaction list (ledger engine #{ledger_engine ? "on" : "off"})" do
        mark_repayment

        body = with_engine(ledger_engine) { get :index, params: { id: event.public_id }, as: :json }

        by_id = body["data"].index_by { |tx| tx["id"] }
        expect(by_id[expense.local_hcb_code.public_id]["repayment"]["repaid_by"].sole["id"]).to eq(income.local_hcb_code.public_id)
        expect(by_id[income.local_hcb_code.public_id]["repayment"]["repays"].sole["id"]).to eq(expense.local_hcb_code.public_id)
      end
    end

    context "by transfer" do
      let(:sender) { create(:event) }

      before do
        # So the sender's side of the transfer is visible too
        create(:organizer_position, user:, event: sender, role: :manager)
      end

      # A transaction standing in for one side of a transfer
      def transfer_side(side, event:, amount_cents:)
        ct = create(:canonical_transaction, event:, amount_cents:)
        ct.ledger_item.update_columns(linked_object_type: side.class.polymorphic_name, linked_object_id: side.id)
        ct
      end

      # A transfer sent as a repayment of the expense. The repayment is built
      # with it, since a repayment transfer must match what it repays.
      def repayment_transfer(*traits)
        transfer = build(:disbursement, *traits, source_event: sender, event:, amount: 100_00, transfer_type: "repayment")
        transfer.build_repayment(repaid_ledger_item: expense.ledger_item.reload, amount_cents: 100_00)
        transfer.save!
        transfer
      end

      def repayment_of(transaction)
        get :show, params: { id: transaction.local_hcb_code.public_id }, as: :json
        response.parsed_body["repayment"]
      end

      it "shows the transfer on both its sides and on what it repaid" do
        transfer = repayment_transfer(:deposited)
        incoming = transfer_side(transfer.incoming_disbursement, event:, amount_cents: 100_00)
        outgoing = transfer_side(transfer.outgoing_disbursement, event: sender, amount_cents: -100_00)

        expect(repayment_of(expense)["repaid_by"]).to eq([{ "id" => incoming.local_hcb_code.public_id, "ledger_item_id" => incoming.ledger_item.public_id, "transfer" => true, "amount_cents" => 100_00 }])
        expect(repayment_of(incoming)["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "transfer" => false, "amount_cents" => 100_00 }])
        expect(repayment_of(outgoing)["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "transfer" => false, "amount_cents" => 100_00 }])
      end

      it "shows the sender's side of a scheduled transfer, which has no incoming side yet" do
        transfer = repayment_transfer(:scheduled)
        outgoing = transfer_side(transfer.outgoing_disbursement, event: sender, amount_cents: -100_00)

        expect(repayment_of(expense)["repaid_by"]).to eq([{ "id" => outgoing.local_hcb_code.public_id, "ledger_item_id" => outgoing.ledger_item.public_id, "transfer" => true, "amount_cents" => 100_00 }])
      end

      it "shows how much a partial repayment repaid and what's left" do
        transfer = build(:disbursement, :deposited, source_event: sender, event:, amount: 40_00, transfer_type: "repayment")
        transfer.build_repayment(repaid_ledger_item: expense.ledger_item.reload, amount_cents: 40_00)
        transfer.save!
        incoming = transfer_side(transfer.incoming_disbursement, event:, amount_cents: 40_00)

        expect(repayment_of(expense)).to eq(
          "repaid_by"             => [{ "id" => incoming.local_hcb_code.public_id, "ledger_item_id" => incoming.ledger_item.public_id, "transfer" => true, "amount_cents" => 40_00 }],
          "repays"                => [],
          "unrepaid_amount_cents" => 60_00
        )
        expect(repayment_of(incoming)["unrepaid_amount_cents"]).to be_nil
      end

      [:rejected, :errored].each do |state|
        it "leaves out a transfer that was #{state}" do
          transfer = repayment_transfer(state)
          transfer_side(transfer.outgoing_disbursement, event: sender, amount_cents: -100_00)

          expect(repayment_of(expense)).to be_nil
        end
      end

      it "shows what a transfer marked as a repayment afterwards repays, on both its sides" do
        transfer = create(:disbursement, :deposited, source_event: sender, event:, amount: 100_00)
        incoming = transfer_side(transfer.incoming_disbursement, event:, amount_cents: 100_00)
        outgoing = transfer_side(transfer.outgoing_disbursement, event: sender, amount_cents: -100_00)
        RepaymentService::Mark.new(ledger_item: incoming.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: user).run

        expect(repayment_of(expense)["repaid_by"]).to eq([{ "id" => incoming.local_hcb_code.public_id, "ledger_item_id" => incoming.ledger_item.public_id, "transfer" => true, "amount_cents" => 100_00 }])
        expect(repayment_of(incoming)["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "transfer" => false, "amount_cents" => 100_00 }])
        expect(repayment_of(outgoing)["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "transfer" => false, "amount_cents" => 100_00 }])
      end
    end
  end

  describe "an unknown transaction id" do
    it "answers 404 on update" do
      patch :update, params: { event_id: event.public_id, id: "txn_unknown", memo: "New memo", format: :json }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body["error"]).to eq("resource_not_found")
    end

    it "answers 404 on memo_suggestions" do
      get :memo_suggestions, params: { event_id: event.public_id, id: "txn_unknown", format: :json }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body["error"]).to eq("resource_not_found")
    end
  end

  describe "#update" do
    it "tags a transaction with its own org's tag" do
      hcb_code = create_transaction
      tag = create(:tag, event:)

      patch :update, params: { event_id: event.public_id, id: hcb_code.public_id, tag_ids: [tag.public_id] }, format: :json

      expect(response).to have_http_status(:ok)
      expect(hcb_code.ledger_item.reload.tags).to eq([tag])
    end

    it "refuses a tag from another org the user is also in" do
      hcb_code = create_transaction
      other_event = create(:event)
      create(:organizer_position, user:, event: other_event)
      tag = create(:tag, event: other_event)

      patch :update, params: { event_id: event.public_id, id: hcb_code.public_id, tag_ids: [tag.public_id] }, format: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
      expect(hcb_code.ledger_item.reload.tags).to be_empty
    end

    it "renames a transaction on the org in the URL" do
      hcb_code = create_transaction

      patch :update, params: { event_id: event.public_id, id: hcb_code.public_id, memo: "New memo" }, format: :json

      expect(response).to have_http_status(:ok)
      expect(HcbCode.find(hcb_code.id).custom_memo).to eq("New memo")
    end

    it "answers 404 without renaming when the transaction isn't on the org in the URL" do
      hcb_code = create_transaction

      patch :update, params: { event_id: create(:event).public_id, id: hcb_code.public_id, memo: "New memo" }, format: :json

      expect(response).to have_http_status(:not_found)
      expect(HcbCode.find(hcb_code.id).custom_memo).to be_nil
    end
  end

  describe "#memo_suggestions" do
    let(:other_event) { create(:event) }

    # A renamed transaction whose bank memo matches create_transaction's
    def create_renamed_transaction(event:, custom_memo:)
      ct = create(:canonical_transaction, amount_cents: -1234, memo: "Test transaction", custom_memo:, date: Date.current)
      create(:canonical_event_mapping, event:, canonical_transaction: ct)
    end

    # A transaction on both the user's org and other_event
    def create_shared_transaction
      hcb_code = create_transaction
      ct = create(:canonical_transaction, amount_cents: 1234, memo: "Test transaction", date: Date.current)
      create(:canonical_event_mapping, event: other_event, canonical_transaction: ct)
      ct.update_column(:hcb_code, hcb_code.hcb_code) # after mapping, which writes the code

      shared = HcbCode.find(hcb_code.id)
      expect(shared.events).to contain_exactly(event, other_event)
      shared
    end

    before do
      # Only the org check is under test, not how suggestions are ranked
      stub_const("HcbCodeService::SuggestedMemos", Class.new(HcbCodeService::SuggestedMemos) do
        def initialize(**) = super(**, confidence: 0)
      end)
      create_renamed_transaction(event:, custom_memo: "Our own memo")
      create_renamed_transaction(event: other_event, custom_memo: "Their private memo")
    end

    it "suggests memos from the transaction's org" do
      get :memo_suggestions, params: { event_id: event.public_id, id: create_transaction.public_id }, format: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(["Our own memo"])
    end

    it "answers 404 for an org the transaction isn't on" do
      get :memo_suggestions, params: { event_id: other_event.public_id, id: create_transaction.public_id }, format: :json

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("Their private memo")
    end

    it "refuses the other org on a shared transaction to someone who isn't on it" do
      get :memo_suggestions, params: { event_id: other_event.public_id, id: create_shared_transaction.public_id }, format: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("Their private memo")
    end

    it "refuses a reader of the other org on a shared transaction" do
      create(:organizer_position, user:, event: other_event, role: :reader)

      get :memo_suggestions, params: { event_id: other_event.public_id, id: create_shared_transaction.public_id }, format: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("Their private memo")
    end

    it "suggests memos on a shared transaction from the user's own org" do
      get :memo_suggestions, params: { event_id: event.public_id, id: create_shared_transaction.public_id }, format: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(["Our own memo"])
    end
  end

  describe "restricted tokens" do
    def get_show_with(scopes)
      request.headers["Authorization"] = "Bearer #{create(:api_token, user:, scopes:).token}"
      get :show, params: { id: create_transaction.public_id }, format: :json
    end

    it "lets a restricted token through with the action's scope" do
      get_show_with("restricted ledgers:read")

      expect(response).to have_http_status(:ok)
    end

    it "refuses a restricted token without the action's scope" do
      get_show_with("restricted read")

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end

    it "refuses a restricted token on an action with no declared scope" do
      request.headers["Authorization"] = "Bearer #{create(:api_token, user:, scopes: "restricted ledgers:read").token}"
      get :memo_suggestions, params: { event_id: event.public_id, id: create_transaction.public_id }, format: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end
  end
end
