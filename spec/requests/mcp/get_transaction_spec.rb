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

  # New transfers of some types are refused at validation, and others need a
  # balance, so save past it.
  def save_unvalidated(record)
    record.run_callbacks(:validation) { true } # fills in columns such as ledger_id
    record.tap { |r| r.save!(validate: false) }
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

      expect(details).to include("recipient_name" => "Orpheus Inc", "status" => "pending", "payment_for" => "Stickers", "created_at" => transfer.created_at.iso8601)
      expect(details.keys).not_to include("sent_at", "approved_at")
      expect(details.to_json).not_to include("021000021", "123456789", transfer.recipient_email)
    end

    it "gives a wire's recipient, without its account number or email" do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
      create_transaction(amount_cents: 1000_00) # enough to send it
      wire = create(:wire, event:, recipient_name: "Berlin GmbH", amount_cents: 500_00, currency: "USD")

      details = get_transaction(create_linked_transaction(wire))["details"]

      expect(details).to include("recipient_name" => "Berlin GmbH", "status" => "pending", "created_at" => wire.created_at.iso8601, "amount_cents" => 500_00, "currency" => "USD", "recipient_country" => wire.recipient_country)
      expect(details.keys).not_to include("sent_at", "approved_at")
      expect(details.to_json).not_to include("DE89370400440532013000", "DEUTDEDB", wire.recipient_email)
    end

    it "gives the organizations on each side of an HCB transfer" do
      other = create(:event, name: "Other Org")
      disbursement = create(:disbursement, source_event: event, event: other, name: "For snacks", requested_by: user)

      details = get_transaction(create_linked_transaction(Disbursement::Outgoing.find(disbursement.id)))["details"]

      expect(details).to include(
        "reason"       => "For snacks",
        "status"       => "pending",
        "created_at"   => disbursement.created_at.iso8601,
        "from"         => { "id" => event.public_id, "name" => "Hack Club HQ" },
        "to"           => { "id" => other.public_id, "name" => "Other Org" },
        "requested_by" => { "slug" => user.slug, "name" => user.name }
      )
      expect(details).not_to have_key("transferred_at")
    end

    it "gives the same details from the receiving side of an HCB transfer" do
      other = create(:event, name: "Other Org")
      disbursement = create(:disbursement, :deposited, source_event: other, event:, name: "For snacks", requested_by: user)

      item = create_linked_transaction(Disbursement::Incoming.find(disbursement.id), amount_cents: 12_34)
      expect(item.linked_object_type).to eq("Disbursement::Incoming")

      expect(get_transaction(item)["details"]).to include(
        "reason"         => "For snacks",
        "status"         => "fulfilled",
        "from"           => { "id" => other.public_id, "name" => "Other Org" },
        "to"             => { "id" => event.public_id, "name" => "Hack Club HQ" },
        "transferred_at" => disbursement.pending_at.iso8601
      )
    end

    it "gives an old Lob check's recipient, status and dates, without the address" do
      # Check and LobAddress are read-only models now, so insert the rows.
      address_id = LobAddress.insert!({ name: "Orpheus Dino", address1: "15 Falls Road", event_id: event.id, created_at: Time.current, updated_at: Time.current }).first["id"]
      check_id = Check.insert!({
                                 aasm_state: "in_transit_and_processed", amount: 12_34, lob_address_id: address_id, creator_id: user.id, memo: "Venue",
                                 payment_for: "Venue deposit", approved_at: Time.utc(2022, 3, 2, 12), send_date: Time.utc(2022, 3, 4, 12),
                                 expected_delivery_date: Time.utc(2022, 3, 9, 12), created_at: Time.utc(2022, 3, 1, 12), updated_at: Time.utc(2022, 3, 1, 12)
                               }).first["id"]

      details = get_transaction(create_linked_transaction(Check.find(check_id)))["details"]

      expect(details).to eq(
        "recipient_name"         => "Orpheus Dino",
        "status"                 => "in_transit",
        "payment_for"            => "Venue deposit",
        "created_at"             => Time.utc(2022, 3, 1, 12).in_time_zone.iso8601,
        "approved_at"            => Time.utc(2022, 3, 2, 12).in_time_zone.iso8601,
        "send_date"              => "2022-03-04",
        "expected_delivery_date" => "2022-03-09",
        "memo"                   => "Venue"
      )
    end

    it "gives a mailed check's recipient, status and approval, without the address or email" do
      check = save_unvalidated(IncreaseCheck.new(
                                 event:, user:, amount: 55_00, recipient_name: "Orpheus", recipient_email: "payee@example.com", memo: "Venue", payment_for: "Venue deposit",
                                 address_line1: "24 New Hampshire", address_city: "Irvine", address_state: "CA", address_zip: "92602"
                               ))
      check.update_columns(aasm_state: "approved", approved_at: 1.hour.ago, increase_status: "mailed", check_number: "1042")

      details = get_transaction(create_linked_transaction(check))["details"]

      expect(details).to eq(
        "recipient_name" => "Orpheus",
        "status"         => "on_the_way",
        "payment_for"    => "Venue deposit",
        "created_at"     => check.created_at.iso8601,
        "approved_at"    => check.approved_at.iso8601,
        "memo"           => "Venue",
        "check_number"   => "1042"
      )
    end

    it "gives a PayPal transfer's recipient and status, without their email" do
      transfer = save_unvalidated(PaypalTransfer.new(event:, user:, amount_cents: 25_00, memo: "Stickers", payment_for: "Sticker order", recipient_name: "Orpheus", recipient_email: "payee@example.com"))
      transfer.update_columns(aasm_state: "rejected")

      details = get_transaction(create_linked_transaction(transfer))["details"]

      expect(details).to eq("recipient_name" => "Orpheus", "status" => "rejected", "payment_for" => "Sticker order", "created_at" => transfer.created_at.iso8601)
    end

    describe "for a Wise transfer" do
      let(:transfer) do
        save_unvalidated(WiseTransfer.new(
                           event:, user:, amount_cents: 100_00, currency: "GBP", quoted_usd_amount_cents: 130_00, recipient_country: "GB",
                           recipient_name: "Fiona Hackworth", recipient_email: "fiona@example.com", payment_for: "Speaker fee"
                         ))
      end

      it "leaves out when it was sent until it has been, and the recipient's email" do
        details = get_transaction(create_linked_transaction(transfer))["details"]

        expect(details).to eq(
          "recipient_name"    => "Fiona Hackworth",
          "status"            => "pending",
          "payment_for"       => "Speaker fee",
          "created_at"        => transfer.created_at.iso8601,
          "recipient_country" => "GB",
          "amount_cents"      => 100_00,
          "currency"          => "GBP"
        )
      end

      it "gives when it was approved and sent" do
        transfer.update_columns(aasm_state: "sent", created_at: 3.days.ago, approved_at: 2.days.ago, sent_at: 1.day.ago)

        details = get_transaction(create_linked_transaction(transfer))["details"]

        expect(details).to include("status" => "sent", "created_at" => transfer.created_at.iso8601, "approved_at" => transfer.approved_at.iso8601, "sent_at" => transfer.sent_at.iso8601)
      end
    end

    it "gives a check deposit's status and estimated arrival date" do
      image = ->(filename) { { io: file_fixture("receipt.png").open, filename:, content_type: "image/png" } }
      deposit = CheckDeposit.create!(event:, created_by: user, amount_cents: 25_00, front: image.call("front.png"), back: image.call("back.png"))
      allow_any_instance_of(CheckDeposit).to receive(:submitted_to_column_at).and_return(Time.utc(2026, 3, 2, 17))

      details = get_transaction(create_linked_transaction(deposit, amount_cents: 25_00))["details"]

      expect(details).to eq("status" => "processing", "estimated_arrival_date" => "2026-03-09")
    end

    it "gives a reimbursement payout's report" do
      report = create(:reimbursement_report, event:, user:, name: "Hackathon travel")
      payout = Reimbursement::ExpensePayout.new(event:, expense: create(:reimbursement_expense, report:, memo: "Flights"), amount_cents: -10_00)
      payout.save!(validate: false)

      expect(get_transaction(create_linked_transaction(payout))["details"]).to eq("report_id" => report.public_id, "report_name" => "Hackathon travel")
    end

    it "gives an invoice's sponsor and status, without the sponsor's email or address" do
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
      sponsor = create(:sponsor, event:, name: "Big Sponsor")
      invoice = create(:invoice, sponsor:, event:, item_description: "Gold tier", item_amount: 1000_00, due_date: 2.days.from_now)

      details = get_transaction(create_linked_transaction(invoice, amount_cents: 1000_00))["details"]

      expect(details).to include("invoice_id" => invoice.public_id, "sponsor_name" => "Big Sponsor", "status" => "due_soon", "description" => "Gold tier", "amount_cents" => 1000_00)
      expect(details.to_json).not_to include(sponsor.contact_email, sponsor.address_line1)
    end

    it "gives a donor's name and message, without their email" do
      stub_donation_payment_intent_creation
      donation = create(:donation, event:, name: "Generous Donor", message: "Go team!")

      details = get_transaction(create_linked_transaction(donation, amount_cents: 50_00))["details"]

      expect(details).to include("donor_name" => "Generous Donor", "message" => "Go team!", "recurring" => false, "status" => "pending")
      expect(details.to_json).not_to include(donation.email)
    end

    it "keeps an anonymous donor anonymous" do
      stub_donation_payment_intent_creation
      donation = create(:donation, event:, name: "Secret Donor", anonymous: true)

      details = get_transaction(create_linked_transaction(donation, amount_cents: 50_00))["details"]

      expect(details).to include("donor_name" => "Anonymous Donor")
      expect(details.to_json).not_to include("Secret Donor", donation.email)
    end

    it "keeps a donor anonymous when only their recurring donation is" do
      recurring_donation = RecurringDonation.create!(event:, name: "Secret Donor", email: "secret@example.com", amount: 50_00, anonymous: true, stripe_subscription_id: "sub_123")
      donation = Donation.new(event:, recurring_donation:, name: "Secret Donor", email: "secret@example.com", amount: 50_00, anonymous: false)
      donation.save!(validate: false)

      details = get_transaction(create_linked_transaction(donation, amount_cents: 50_00))["details"]

      expect(details).to include("donor_name" => "Anonymous Donor", "recurring" => true, "status" => "pending")
      expect(details.to_json).not_to include("Secret Donor", "secret@example.com")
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

  it "shows a cardholder outside the organization their own charge's details and comments" do
    cardholder = create(:user)
    card = create(:stripe_card, :with_stripe_id, event:, initially_activated: true, stripe_cardholder: create(:stripe_cardholder, user: cardholder))
    charge = create(:raw_pending_stripe_transaction).card_charge
    charge.update_columns(stripe_card_id: card.id)
    item = create_linked_transaction(charge)
    create(:comment, commentable: item, user:, content: "Please add a receipt")
    create(:comment, commentable: item, user:, content: "Admins only", admin_only: true)

    result = call_tool("get_transaction", { transaction_id: item.public_id }, token: create(:api_token, user: cardholder, scopes: "mcp"))

    expect(result["isError"]).to be_falsey, result.dig("content", 0, "text")
    expect(result.dig("structuredContent", "details")).to eq("card_id" => card.public_id, "card_last4" => "9876")
    expect(result.dig("structuredContent", "comments").pluck("content")).to eq(["Please add a receipt"])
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
