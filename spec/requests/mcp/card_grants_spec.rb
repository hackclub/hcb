# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP card grant tools", type: :request do
  let(:user) { create(:user) }
  let(:event) { create(:event, :with_positive_balance, name: "Hack Club HQ", plan_type: Event::Plan::HackClubAffiliate) }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
  end

  def create_grant(event: self.event, recipient: create(:user), activated: true, **attributes)
    card = create(:stripe_card, :with_stripe_id, event:, initially_activated: activated, stripe_cardholder: create(:stripe_cardholder, user: recipient))
    create(:card_grant, event:, user: recipient, stripe_card: card, **attributes)
  end

  # Spends `amount_cents` of the grant on its card, as a card charge on the grant's ledger.
  def spend(grant, amount_cents)
    item = create(:canonical_pending_transaction, event: grant.event, amount_cents: -amount_cents, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card: grant.stripe_card)).local_hcb_code.ledger_item
    Ledger::Mapping.map_primary!(ledger: grant.ledger, ledger_item: item, mapped_by: create(:user, :make_admin))
    item.refresh!
  end

  # A grant in each state the web shows, keyed by the `state` it should have.
  def create_grant_in_each_state
    grants = {
      "active"                     => create_grant(amount_cents: 1_00),
      "invited"                    => create(:card_grant, event:, stripe_card: nil, amount_cents: 1_00),
      "frozen"                     => create_grant(amount_cents: 1_00),
      "fraudulent"                 => create_grant(amount_cents: 1_00),
      "converted_to_reimbursement" => create_grant(amount_cents: 1_00),
      "returned"                   => create_grant(amount_cents: 1_00),
      "expired"                    => create_grant(amount_cents: 1_00)
    }
    grants["frozen"].stripe_card.update!(stripe_status: "inactive")
    CardGrant::PreAuthorization.create!(card_grant: grants["fraudulent"], aasm_state: "fraudulent", product_url: "https://example.com")
    grants["converted_to_reimbursement"].update!(status: :canceled)
    create(:reimbursement_report, event:, user: grants["converted_to_reimbursement"].user, card_grant: grants["converted_to_reimbursement"])
    grants["returned"].update!(status: :canceled)
    grants["expired"].update!(status: :expired)
    grants
  end

  describe "list_card_grants" do
    def list_card_grants(**arguments)
      call_tool("list_card_grants", arguments)
    end

    it "lists the grants the user has been given, without an organization" do
      grant = create_grant(recipient: user, amount_cents: 50_00, purpose: "Raffle prize")
      create_grant # someone else's

      result = list_card_grants

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "card_grants")).to contain_exactly(
        hash_including(
          "id"           => grant.public_id,
          "amount_cents" => 50_00,
          "status"       => "active",
          "state"        => "active",
          "purpose"      => "Raffle prize",
          "recipient"    => { "slug" => user.slug, "name" => user.name },
          "organization" => { "id" => event.public_id, "name" => "Hack Club HQ" },
          "card"         => { "id" => grant.stripe_card.public_id, "last4" => "9876" },
          "url"          => end_with("/grants/#{grant.hashid}")
        )
      )
      expect(result.dig("structuredContent", "has_more")).to be(false)
    end

    it "lists an organization's grants for its members, newest first, with each one's balance and locks" do
      create(:organizer_position, user:, event:, role: :reader)
      recipient = create(:user, email: "grantee@example.com")
      older = create_grant(recipient:, amount_cents: 100_00, created_at: 2.days.ago)
      newer = create_grant(recipient:, amount_cents: 20_00, merchant_lock: ["123456"], category_lock: ["bakeries"], keyword_lock: "pizza", activated: false)
      spend(older, 30_00)
      spend(newer, 5_00)
      create_grant(event: create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)) # another organization's

      result = list_card_grants(organization_id: event.public_id)

      expect(result["isError"]).to be_falsey
      content = result["structuredContent"]
      expect(content["organization"]).to include("id" => event.public_id)
      expect(content["card_grants"].pluck("id")).to eq([newer.public_id, older.public_id])

      older_result, newer_result = content["card_grants"].values_at(1, 0)
      expect(older_result).to include("amount_cents" => 100_00, "balance_cents" => 70_00)
      expect(newer_result).to include(
        "amount_cents"       => 20_00,
        "balance_cents"      => 15_00,
        "allowed_merchants"  => [hash_including("id" => "123456")],
        "allowed_categories" => [hash_including("key" => "bakeries")],
        "keyword_lock"       => "pizza",
        "expires_on"         => newer.expiration_at.iso8601,
        # Not activated yet, so no last 4 digits, as in the v4 API
        "card"               => { "id" => newer.stripe_card.public_id }
      )

      expect(result.to_json).not_to include("grantee@example.com")
    end

    it "gives each grant the state the web shows, next to its status" do
      create(:organizer_position, user:, event:, role: :reader)
      grants = create_grant_in_each_state

      results = list_card_grants(organization_id: event.public_id).dig("structuredContent", "card_grants").index_by { |grant| grant["id"] }

      expect(grants.to_h { |state, grant| [state, results[grant.public_id].values_at("status", "state")] }).to eq(
        "active"                     => ["active", "active"],
        "invited"                    => ["active", "invited"],
        "frozen"                     => ["active", "frozen"],
        "fraudulent"                 => ["active", "fraudulent"],
        "converted_to_reimbursement" => ["canceled", "converted_to_reimbursement"],
        "returned"                   => ["canceled", "returned"],
        "expired"                    => ["expired", "expired"]
      )
      expect(results[grants["invited"].public_id]).not_to have_key("card")
    end

    it "pages" do
      create(:organizer_position, user:, event:)
      grants = Array.new(3) { |i| create_grant(created_at: i.days.ago) }

      first_page = list_card_grants(organization_id: event.public_id, limit: 2)["structuredContent"]
      expect(first_page["card_grants"].pluck("id")).to eq(grants.first(2).map(&:public_id))
      expect(first_page).to include("has_more" => true, "next_offset" => 2)

      second_page = list_card_grants(organization_id: event.public_id, limit: 2, offset: 2)["structuredContent"]
      expect(second_page["card_grants"].pluck("id")).to eq([grants.last.public_id])
      expect(second_page["has_more"]).to be(false)
      expect(second_page).not_to have_key("next_offset")
    end

    it "doesn't run a query per grant" do
      create(:organizer_position, user:, event:)
      create_grant(merchant_lock: ["123456"], amount_cents: 1_00)
      create_grant_in_each_state

      count_queries = lambda do
        count = 0
        callback = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { list_card_grants(organization_id: event.public_id) }
        count
      end

      count_queries.call # warm up
      one = count_queries.call
      3.times { create_grant(merchant_lock: ["123456"], amount_cents: 1_00) }
      create_grant_in_each_state

      expect(count_queries.call).to eq(one)
    end

    it "refuses an organization the user isn't on, even for admins and grantees" do
      create_grant(recipient: user)

      expect(list_card_grants(organization_id: event.public_id)).to include("isError" => true)

      user.update!(access_level: :admin)
      result = list_card_grants(organization_id: event.public_id)
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
    end

    it "says when the organization doesn't exist" do
      result = list_card_grants(organization_id: "org_nope")

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to start_with("Not found.")
    end
  end

  describe "get_card_grant" do
    def get_card_grant(card_grant_id)
      call_tool("get_card_grant", { card_grant_id: })
    end

    it "returns a grant to its recipient, with its own balance" do
      grant = create_grant(recipient: user, amount_cents: 40_00)
      other = create_grant(recipient: user, amount_cents: 60_00)
      spend(grant, 10_00)
      spend(other, 25_00)

      result = get_card_grant(grant.public_id)

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include(
        "id"            => grant.public_id,
        "amount_cents"  => 40_00,
        "balance_cents" => 30_00,
        "status"        => "active",
        "state"         => "active",
        "card"          => { "id" => grant.stripe_card.public_id, "last4" => "9876" }
      )
      expect(get_card_grant(other.public_id)["structuredContent"]).to include("amount_cents" => 60_00, "balance_cents" => 35_00)
    end

    def list_grants_recipient
      call_tool("list_card_grants", { organization_id: event.public_id }).dig("structuredContent", "card_grants", 0, "recipient")
    end

    it "says when a grant is still only an invitation" do
      grant = create(:card_grant, event:, user:, stripe_card: nil)

      content = get_card_grant(grant.public_id)["structuredContent"]

      expect(content).to include("status" => "active", "state" => "invited")
      expect(content).not_to have_key("card")
    end

    it "returns a grant to the organization's members, without the address it was sent to" do
      create(:organizer_position, user:, event:, role: :reader)
      grant = create_grant(recipient: create(:user, email: "grantee@example.com"))

      result = get_card_grant(grant.public_id)

      expect(result["isError"]).to be_falsey
      # Nor their slug, which can be the start of that address
      expect(result["structuredContent"]["recipient"]).to eq("name" => grant.user.name)
      expect(result.to_json).not_to include("grantee@example.com")
      expect(list_grants_recipient).to eq("name" => grant.user.name)

      # Members can see the address on the web
      OrganizerPosition.find_by!(user:, event:).update!(role: :member)
      expect(get_card_grant(grant.public_id)["structuredContent"]["recipient"]).to eq("slug" => grant.user.slug, "name" => grant.user.name)
      expect(list_grants_recipient).to include("slug" => grant.user.slug)
    end

    it "refuses everyone else, admins included" do
      grant = create_grant

      expect(get_card_grant(grant.public_id)).to include("isError" => true)

      user.update!(access_level: :admin)
      result = get_card_grant(grant.public_id)
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
    end

    it "says when the grant doesn't exist" do
      result = get_card_grant("cdg_nope")

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to start_with("Not found.")
    end
  end
end
