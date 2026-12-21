# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP get_transaction", type: :request do
  include DonationSupport

  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before { create(:organizer_position, user:, event:) }

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
  end

  def create_transaction(amount_cents: -1234, memo: "Test transaction", event: self.event)
    ct = create(:canonical_transaction, amount_cents:, memo:, date: Date.current)
    create(:canonical_event_mapping, event:, canonical_transaction: ct)
    hcb_code = ct.reload.local_hcb_code

    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)

    hcb_code
  end

  # A transaction whose ledger item is linked to `object`.
  def create_linked_transaction(object, **options)
    hcb_code = create_transaction(**options)
    hcb_code.ledger_item.update_columns(linked_object_type: object.class.polymorphic_name, linked_object_id: object.id)
    hcb_code.ledger_item
  end

  def get_transaction(item)
    result = call_tool("get_transaction", { transaction_id: item.public_id })
    expect(result["isError"]).to be_falsey, result.dig("content", 0, "text")
    result["structuredContent"]
  end

  describe "comments" do
    it "lists the comments others can see, oldest first, leaving out admin-only ones" do
      item = create_transaction.ledger_item
      author = create(:user, full_name: "Orpheus Dino")
      newer = create(:comment, commentable: item, user: author, content: "Second", created_at: 1.minute.ago)
      older = create(:comment, commentable: item, user: author, content: "First", created_at: 1.hour.ago)
      older.file.attach(io: StringIO.new("hi"), filename: "note.txt", content_type: "text/plain")
      create(:comment, commentable: item, user: author, content: "Admins only", admin_only: true)

      comments = get_transaction(item)["comments"]

      expect(comments.pluck("content")).to eq(["First", "Second"])
      expect(comments.first).to include("id" => older.public_id, "author" => { "slug" => author.slug, "name" => author.name }, "has_file" => true)
      expect(comments.second).to include("id" => newer.public_id, "has_file" => false)
      expect(comments.first.keys).to contain_exactly("id", "author", "content", "has_file", "created_at")
    end

    it "doesn't show admin-only comments to an admin either" do
      user.update!(access_level: :admin)
      item = create_transaction.ledger_item
      create(:comment, commentable: item, content: "Admins only", admin_only: true)

      expect(get_transaction(item)["comments"]).to eq([])
    end

    it "is empty for a transaction with no comments" do
      expect(get_transaction(create_transaction.ledger_item)["comments"]).to eq([])
    end
  end

  describe "details" do
    it "is left out for a transaction with no linked object" do
      expect(get_transaction(create_transaction.ledger_item)).not_to have_key("details")
    end

    it "gives an ACH transfer's recipient and status, without account or routing numbers or email" do
      create_transaction(amount_cents: 1000_00) # enough to send it
      transfer = create(:ach_transfer, event:, recipient_name: "Orpheus Inc", payment_for: "Stickers", routing_number: "021000021", account_number: "123456789")

      details = get_transaction(create_linked_transaction(transfer))["details"]

      expect(details).to include("recipient_name" => "Orpheus Inc", "status" => transfer.status_text, "payment_for" => "Stickers", "sent_at" => transfer.created_at.iso8601)
      expect(details.to_json).not_to include("021000021", "123456789", transfer.recipient_email)
    end

    it "gives a wire's recipient, without its account number or email" do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
      create_transaction(amount_cents: 1000_00) # enough to send it
      wire = create(:wire, event:, recipient_name: "Berlin GmbH", amount_cents: 500_00, currency: "USD")

      details = get_transaction(create_linked_transaction(wire))["details"]

      expect(details).to include("recipient_name" => "Berlin GmbH", "status" => wire.state_text, "amount_cents" => 500_00, "currency" => "USD", "recipient_country" => wire.recipient_country)
      expect(details.to_json).not_to include("DE89370400440532013000", "DEUTDEDB", wire.recipient_email)
    end

    it "gives the organizations on each side of an HCB transfer" do
      other = create(:event, name: "Other Org")
      disbursement = create(:disbursement, source_event: event, event: other, name: "For snacks", requested_by: user)

      details = get_transaction(create_linked_transaction(Disbursement::Outgoing.find(disbursement.id)))["details"]

      expect(details).to include(
        "reason"       => "For snacks",
        "status"       => disbursement.state_text,
        "from"         => { "id" => event.public_id, "name" => "Hack Club HQ" },
        "to"           => { "id" => other.public_id, "name" => "Other Org" },
        "requested_by" => { "slug" => user.slug, "name" => user.name }
      )
    end

    it "gives an invoice's sponsor and status, without the sponsor's email or address" do
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
      sponsor = create(:sponsor, event:, name: "Big Sponsor")
      invoice = create(:invoice, sponsor:, event:, item_description: "Gold tier", item_amount: 1000_00)

      details = get_transaction(create_linked_transaction(invoice, amount_cents: 1000_00))["details"]

      expect(details).to include("invoice_id" => invoice.public_id, "sponsor_name" => "Big Sponsor", "status" => invoice.state_text, "description" => "Gold tier", "amount_cents" => 1000_00)
      expect(details.to_json).not_to include(sponsor.contact_email, sponsor.address_line1)
    end

    it "gives a donor's name and message, without their email" do
      stub_donation_payment_intent_creation
      donation = create(:donation, event:, name: "Generous Donor", message: "Go team!")

      details = get_transaction(create_linked_transaction(donation, amount_cents: 50_00))["details"]

      expect(details).to include("donor_name" => "Generous Donor", "message" => "Go team!", "recurring" => false, "status" => donation.state_text)
      expect(details.to_json).not_to include(donation.email)
    end

    it "keeps an anonymous donor anonymous" do
      stub_donation_payment_intent_creation
      donation = create(:donation, event:, name: "Secret Donor", anonymous: true)

      details = get_transaction(create_linked_transaction(donation, amount_cents: 50_00))["details"]

      expect(details).to include("donor_name" => "Anonymous Donor")
      expect(details.to_json).not_to include("Secret Donor", donation.email)
    end

    it "gives a card charge's card's last four digits, and nothing else about the card" do
      card = create(:stripe_card, :with_stripe_id, event:, initially_activated: true)
      charge = create(:raw_pending_stripe_transaction).card_charge
      charge.update_columns(stripe_card_id: card.id)

      result = get_transaction(create_linked_transaction(charge))

      expect(result["details"]).to eq("card_id" => card.public_id, "card_last4" => "9876")
      expect(result.to_json).not_to include("2030")
    end

    it "leaves out the last four digits of a card that was never activated" do
      card = create(:stripe_card, :with_stripe_id, event:, initially_activated: false)
      charge = create(:raw_pending_stripe_transaction).card_charge
      charge.update_columns(stripe_card_id: card.id)

      expect(get_transaction(create_linked_transaction(charge))).not_to have_key("details")
    end
  end

  it "refuses a transaction on someone else's organization, admin or not" do
    item = create_transaction(event: create(:event)).ledger_item
    create(:comment, commentable: item, content: "Secret")

    [false, true].each do |admin|
      user.update!(access_level: :admin) if admin

      result = call_tool("get_transaction", { transaction_id: item.public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
      expect(result.to_json).not_to include("Secret")
    end
  end

  it "reports a missing transaction" do
    result = call_tool("get_transaction", { transaction_id: "lit_doesnotexist" })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to include("Not found")
  end
end
