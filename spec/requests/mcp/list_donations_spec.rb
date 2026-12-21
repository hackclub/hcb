# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP list_donations", type: :request do
  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before do
    create(:organizer_position, user:, event:)
    allow_any_instance_of(Donation).to receive(:create_stripe_payment_intent).and_return(true)
  end

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
  end

  def list_donations(**arguments)
    call_tool("list_donations", { organization_id: event.public_id, **arguments })
  end

  it "lists the organization's donations, newest first, without the donors' contact details" do
    older = create(:donation, event:, name: "Ada Lovelace", email: "ada@example.test", amount: 2_500, message: "Keep hacking!",
                              aasm_state: "deposited", in_transit_at: 3.days.ago, created_at: 3.days.ago,
                              utm_source: "newsletter", referrer: "https://secret.example.test")
    newer = create(:donation, event:, name: "Grace Hopper", email: "grace@example.test", anonymous: true, aasm_state: "in_transit")
    create(:donation, event:) # still pending
    create(:donation, event: create(:event), aasm_state: "deposited") # another organization's

    result = list_donations

    expect(result["isError"]).to be_falsey
    content = result["structuredContent"]
    expect(content["organization"]).to include("id" => event.public_id)
    expect(content["donations"].pluck("id")).to eq([newer.public_id, older.public_id])
    expect(content["donations"].last).to include(
      "amount_cents" => 2_500,
      "status"       => "deposited",
      "donor_name"   => "Ada Lovelace",
      "message"      => "Keep hacking!",
      "recurring"    => false,
      "donated_at"   => older.in_transit_at.iso8601,
      "url"          => Rails.application.routes.url_helpers.donation_url(older)
    )
    expect(content["donations"].first).to include("donor_name" => "Anonymous Donor", "status" => "deposited", "in_transit" => true)

    text = result.dig("content", 0, "text")
    expect(text).not_to include("Grace Hopper")
    expect(text).not_to include("example.test")
    expect(text).not_to include("newsletter")
  end

  it "leaves out the donor's name when they didn't give one" do
    donation = create(:donation, event:, aasm_state: "deposited")
    donation.update_column(:name, "")

    donations = list_donations.dig("structuredContent", "donations")

    expect(donations.pluck("id")).to eq([donation.public_id])
    expect(donations.first).not_to have_key("donor_name")
  end

  it "filters by status" do
    deposited = create(:donation, event:, aasm_state: "deposited")
    in_transit = create(:donation, event:, aasm_state: "in_transit")
    refunded = create(:donation, event:, aasm_state: "refunded")
    failed = create(:donation, event:, aasm_state: "failed")

    ids = ->(status) { list_donations(status:).dig("structuredContent", "donations").pluck("id") }

    expect(ids.call("deposited")).to contain_exactly(deposited.public_id, in_transit.public_id)
    expect(ids.call("refunded")).to contain_exactly(refunded.public_id)
    expect(ids.call("failed")).to contain_exactly(failed.public_id)
  end

  it "pages through donations" do
    donations = 3.times.map { |i| create(:donation, event:, aasm_state: "deposited", created_at: i.days.ago) }

    first_page = list_donations(limit: 2)["structuredContent"]
    expect(first_page["donations"].pluck("id")).to eq(donations.first(2).map(&:public_id))
    expect(first_page).to include("has_more" => true, "next_offset" => 2)

    second_page = list_donations(limit: 2, offset: 2)["structuredContent"]
    expect(second_page["donations"].pluck("id")).to eq([donations.last.public_id])
    expect(second_page["has_more"]).to be(false)
  end

  it "lists donations for a reader" do
    reader = create(:user)
    create(:organizer_position, user: reader, event:, role: :reader)

    result = call_tool("list_donations", { organization_id: event.public_id }, token: create(:api_token, user: reader, scopes: "mcp"))

    expect(result["isError"]).to be_falsey
    expect(result["structuredContent"]).to have_key("donations")
  end

  it "refuses organizations the user isn't on, even transparent ones" do
    other = create(:event, is_public: true)
    create(:donation, event: other, aasm_state: "deposited")

    result = call_tool("list_donations", { organization_id: other.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "doesn't give admins their admin access" do
    user.update!(access_level: :admin)
    other = create(:event)

    result = call_tool("list_donations", { organization_id: other.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "says when the organization doesn't exist" do
    result = call_tool("list_donations", { organization_id: "org_nope" })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to start_with("Not found.")
  end
end
