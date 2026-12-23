# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP card tools", type: :request do
  let(:user) { create(:user, full_name: "Card Holder") }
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

  def create_transaction(amount_cents: -1234, memo: "Test transaction", event: self.event, card_grant: nil)
    ct = create(:canonical_transaction, amount_cents:, memo:, date: Date.current)
    create(:canonical_event_mapping, event:, canonical_transaction: ct, subledger: card_grant&.subledger)
    hcb_code = ct.reload.local_hcb_code

    Ledger::Mapping.map_primary!(ledger: (card_grant || event).ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)

    hcb_code
  end

  def create_card(holder: user, event: self.event, **attributes)
    create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: StripeCardholder.find_by(user: holder) || create(:stripe_cardholder, user: holder), initially_activated: true, **attributes)
  end

  # A charge on `card`, on its card grant's ledger if it has one, otherwise the organization's.
  def create_card_charge(card, memo: "Card charge")
    hcb_code = create_transaction(memo:, event: card.event, card_grant: card.card_grant)
    hcb_code.ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: CardCharge.create!(stripe_card: card, merchant_network_id: "1").id)
    hcb_code.ledger_item
  end

  def expect_no_secrets(content)
    json = content.to_json
    expect(json).not_to include("exp_month", "exp_year", "cvc", "number", "stripe_id", "ic_", "ephemeral")
  end

  describe "list_cards" do
    it "lists your own cards across your organizations" do
      other_event = create(:event, name: "Other org")
      create(:organizer_position, user:, event: other_event)
      card = create_card(name: "Travel", spending_limit_amount: 5000, spending_limit_interval: :monthly)
      other_card = create_card(event: other_event, stripe_status: "inactive", initially_activated: false)
      create_card(holder: create(:user)) # someone else's card, on your organization

      result = call_tool("list_cards")

      expect(result["isError"]).to be_falsey
      cards = result.dig("structuredContent", "cards")
      expect(cards.pluck("id")).to eq([other_card.public_id, card.public_id])
      expect(cards.last).to include(
        "name" => "Travel", "last4" => "9876", "status" => "active", "type" => "virtual", "grant_card" => false,
        "cardholder" => { "slug" => user.slug, "name" => "Card Holder" },
        "organization" => { "id" => event.public_id, "name" => "Hack Club HQ" },
        "spending_limit_cents" => 5000, "spending_limit_interval" => "monthly",
        "url" => end_with("/stripe_cards/#{card.hashid}")
      )
      # Not activated yet: no last four digits, as in the v4 API
      expect(cards.first).to include("status" => "inactive", "organization" => hash_including("id" => other_event.public_id))
      expect(cards.first).not_to have_key("last4")
      expect(result.dig("structuredContent", "has_more")).to be(false)
      expect_no_secrets(result["structuredContent"])
    end

    it "shows a frozen card as frozen" do
      create_card(stripe_status: "inactive")

      expect(call_tool("list_cards").dig("structuredContent", "cards", 0, "status")).to eq("frozen")
    end

    it "lists an organization's cards, everyone's" do
      teammate = create(:user)
      create(:organizer_position, user: teammate, event:)
      mine = create_card
      theirs = create_card(holder: teammate)
      create_card(event: create(:event)) # yours, but on another organization

      result = call_tool("list_cards", { organization_id: event.public_id })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "organization", "id")).to eq(event.public_id)
      expect(result.dig("structuredContent", "cards")).to match([
                                                                  hash_including("id" => theirs.public_id, "last4" => "9876", "cardholder" => hash_including("slug" => teammate.slug)),
                                                                  hash_including("id" => mine.public_id)
                                                                ])
    end

    it "lists your cards from organizations that have been deleted" do
      card = create_card
      card.event.update_columns(deleted_at: Time.current)

      result = call_tool("list_cards")

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "cards").sole).to include("id" => card.public_id)
      expect(result.dig("structuredContent", "cards").sole).not_to have_key("organization")
    end

    it "pages" do
      cards = Array.new(3) { create_card }

      first = call_tool("list_cards", { limit: 2 })["structuredContent"]
      expect(first["cards"].pluck("id")).to eq(cards.reverse.first(2).map(&:public_id))
      expect(first).to include("has_more" => true, "next_offset" => 2)

      second = call_tool("list_cards", { limit: 2, offset: 2 })["structuredContent"]
      expect(second["cards"].pluck("id")).to eq([cards.first.public_id])
      expect(second["has_more"]).to be(false)
      expect(second).not_to have_key("next_offset")
    end

    it "doesn't load each card's associations one by one" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      create_cards = lambda do
        3.times { create_card(holder: create(:user)) }
        3.times { create_card(holder: create(:user)).then { |card| create(:card_grant, event:, user: card.user, stripe_card: card) } }
      end

      create_cards.call
      call_tool("list_cards", { organization_id: event.public_id }) # warm up

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { call_tool("list_cards", { organization_id: event.public_id }) }
      count = queries.size

      create_cards.call
      queries = []
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { call_tool("list_cards", { organization_id: event.public_id }) }

      expect(queries.size).to eq(count)
    end

    it "refuses an organization you're not on" do
      other_event = create(:event)
      create_card(holder: create(:user), event: other_event)

      result = call_tool("list_cards", { organization_id: other_event.public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
    end

    it "gives admins no extra access" do
      user.update!(access_level: :admin)
      other_event = create(:event)

      result = call_tool("list_cards", { organization_id: other_event.public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
    end

    it "says when an organization isn't found" do
      result = call_tool("list_cards", { organization_id: "org_nope" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to start_with("Not found.")
    end
  end

  describe "get_card" do
    it "gets a card with what it has spent and its transactions" do
      create_transaction(amount_cents: 100_00, memo: "Funding")
      card = create_card
      charge = create_card_charge(card, memo: "Pizza")
      create_transaction(memo: "Not a card charge")

      result = call_tool("get_card", { card_id: card.public_id })

      expect(result["isError"]).to be_falsey
      content = result["structuredContent"]
      expect(content).to include(
        "id" => card.public_id, "last4" => "9876", "status" => "active",
        "total_spent_cents" => 1234, "transactions_has_more" => false,
        "balance_available_cents" => 75_32 # $100 less the card charge and the other transaction, $12.34 each
      )
      expect(content["transactions"]).to contain_exactly(hash_including("id" => charge.public_id, "type" => "card_charge", "amount_cents" => -1234))
      expect_no_secrets(content.except("transactions"))
    end

    it "pages the card's transactions" do
      card = create_card
      3.times { |i| create_card_charge(card, memo: "Charge #{i}") }

      content = call_tool("get_card", { card_id: card.public_id, transactions_limit: 2 })["structuredContent"]
      expect(content["transactions"].size).to eq(2)
      expect(content).to include("transactions_has_more" => true, "transactions_next_offset" => 2)

      content = call_tool("get_card", { card_id: card.public_id, transactions_limit: 2, transactions_offset: 2 })["structuredContent"]
      expect(content["transactions"].size).to eq(1)
      expect(content["transactions_has_more"]).to be(false)
    end

    it "caps what a card can spend at the cardholder's spending control" do
      create_transaction(amount_cents: 100_00, memo: "Funding")
      card = create_card
      control = OrganizerPosition::Spending::Control.create!(organizer_position: OrganizerPosition.find_by!(user:, event:))
      control.allowances.create!(amount_cents: 25_00, authorized_by: create(:user))

      expect(call_tool("get_card", { card_id: card.public_id }).dig("structuredContent", "balance_available_cents")).to eq(25_00)

      # An allowance larger than the organization's balance doesn't raise it
      control.allowances.create!(amount_cents: 200_00, authorized_by: create(:user))

      expect(call_tool("get_card", { card_id: card.public_id }).dig("structuredContent", "balance_available_cents")).to eq(100_00)
    end

    it "gets your card grant's card on an organization you're not on" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      grantor = create(:event)
      card = create_card(event: grantor)
      card_grant = create(:card_grant, event: grantor, user:, stripe_card: card)
      expect(card.reload.subledger).to eq(card_grant.subledger)
      create_transaction(amount_cents: 500_00, memo: "Organization's money", event: grantor)
      create_transaction(amount_cents: 50_00, memo: "Grant", event: grantor, card_grant:)
      charge = create_card_charge(card)

      result = call_tool("get_card", { card_id: card.public_id })

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include("id" => card.public_id, "grant_card" => true, "last4" => "9876", "total_spent_cents" => 1234, "balance_available_cents" => 37_66)
      expect(result.dig("structuredContent", "transactions")).to contain_exactly(hash_including("id" => charge.public_id, "amount_cents" => -1234))
      expect(call_tool("list_cards").dig("structuredContent", "cards")).to contain_exactly(hash_including("id" => card.public_id, "grant_card" => true))
    end

    it "shows a grant recipient's slug only to those who can see their email" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      recipient = create(:user, full_name: "Dino Saur")
      card = create_card(holder: recipient)
      card_grant = create(:card_grant, event:, user: recipient, stripe_card: card)
      create_transaction(amount_cents: 50_00, memo: "Grant", card_grant:)
      charge = create_card_charge(card.reload)
      charge.update_columns(author_id: recipient.id)
      author = -> { call_tool("get_transaction", { transaction_id: charge.public_id }).dig("structuredContent", "author") }
      cardholders = lambda do
        [call_tool("get_card", { card_id: card.public_id }).dig("structuredContent", "cardholder"),
         call_tool("list_cards", { organization_id: event.public_id }).dig("structuredContent", "cards", 0, "cardholder")]
      end

      # Keep another manager around so `user` can be demoted
      create(:organizer_position, event:, role: :manager)
      OrganizerPosition.find_by!(user:, event:).update!(role: :member)
      expect(cardholders.call).to all(eq("slug" => recipient.slug, "name" => "Dino Saur"))
      expect(author.call).to eq("slug" => recipient.slug, "name" => "Dino Saur")

      OrganizerPosition.find_by!(user:, event:).update!(role: :reader)
      expect(cardholders.call).to all(eq("name" => "Dino Saur"))
      expect(author.call).to eq("name" => "Dino Saur")
      expect(call_tool("get_card", { card_id: card.public_id }).to_json).not_to include(recipient.slug)
    end

    it "refuses your own card on an organization you've left" do
      card = create_card
      OrganizerPosition.find_by!(user:, event:).destroy

      expect(call_tool("get_card", { card_id: card.public_id })).to include("isError" => true)
      expect(call_tool("list_cards").dig("structuredContent", "cards", 0, "id")).to eq(card.public_id)
    end

    it "leaves out a teammate's last four digits until the card is activated" do
      card = create_card(holder: create(:user), stripe_status: "inactive", initially_activated: false)

      expect(call_tool("get_card", { card_id: card.public_id })["structuredContent"]).not_to have_key("last4")
    end

    it "gets a teammate's card" do
      teammate = create(:user)
      create(:organizer_position, user: teammate, event:)
      card = create_card(holder: teammate)

      result = call_tool("get_card", { card_id: card.public_id })

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include("last4" => "9876", "cardholder" => hash_including("slug" => teammate.slug))
    end

    it "refuses a card on an organization you're not on" do
      card = create_card(holder: create(:user), event: create(:event))

      result = call_tool("get_card", { card_id: card.public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
    end

    it "gives admins no extra access" do
      user.update!(access_level: :admin)
      card = create_card(holder: create(:user), event: create(:event))

      result = call_tool("get_card", { card_id: card.public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
    end

    it "says when a card isn't found" do
      result = call_tool("get_card", { card_id: "crd_nope" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to start_with("Not found.")
    end
  end
end
