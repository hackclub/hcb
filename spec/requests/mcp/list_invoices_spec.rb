# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP list_invoices", type: :request do
  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp") }
  let(:sponsor) { create(:sponsor, event:, name: "Acme Corp", contact_email: "billing@acme.test", address_line1: "1 Secret Lane") }

  before do
    create(:organizer_position, user:, event:)
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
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

  def list_invoices(**arguments)
    call_tool("list_invoices", { organization_id: event.public_id, **arguments })
  end

  it "lists the organization's invoices, newest first, without the sponsor's contact details" do
    older = create(:invoice, sponsor:, item_amount: 10_000, item_description: "Gold sponsorship", created_at: 2.days.ago)
    newer = create(:invoice, sponsor:, item_amount: 5_000, aasm_state: "paid_v2", payout_creation_queued_at: 1.day.ago)
    create(:invoice, sponsor: create(:sponsor)) # another organization's

    result = list_invoices

    expect(result["isError"]).to be_falsey
    content = result["structuredContent"]
    expect(content["organization"]).to include("id" => event.public_id)
    expect(content["invoices"].pluck("id")).to eq([newer.public_id, older.public_id])
    expect(content["invoices"].last).to include(
      "status"         => "Sent",
      "sponsor_name"   => "Acme Corp",
      "description"    => "Gold sponsorship",
      "amount_cents"   => 10_000,
      "due_date"       => older.due_date.to_date.iso8601,
      "transaction_id" => older.ledger_item.public_id,
      "url"            => Rails.application.routes.url_helpers.invoice_url(older)
    )
    expect(content["invoices"].first).to include("status" => "Deposited", "paid_at" => newer.payout_creation_queued_at.iso8601)
    expect(content["has_more"]).to be(false)

    text = result.dig("content", 0, "text")
    expect(text).not_to include("billing@acme.test")
    expect(text).not_to include("1 Secret Lane")
  end

  it "refuses organizations whose plan doesn't include invoices, as the v4 API does" do
    create(:invoice, sponsor:)
    allow_any_instance_of(Event::Plan).to receive(:invoices_enabled?).and_return(false)

    expect(list_invoices["isError"]).to be(true)
  end

  it "refuses unapproved organizations, as the v4 API does" do
    create(:invoice, sponsor:)
    event.update_columns(aasm_state: "unapproved")

    expect(list_invoices["isError"]).to be(true)
  end

  it "lists invoices for a reader" do
    reader = create(:user)
    create(:organizer_position, user: reader, event:, role: :reader)
    invoice = create(:invoice, sponsor:)

    result = call_tool("list_invoices", { organization_id: event.public_id }, token: create(:api_token, user: reader, scopes: "mcp"))

    expect(result["isError"]).to be_falsey
    expect(result.dig("structuredContent", "invoices").pluck("id")).to eq([invoice.public_id])
  end

  it "returns no invoices for an organization that hasn't sent any" do
    result = list_invoices

    expect(result["isError"]).to be_falsey
    expect(result.dig("structuredContent", "invoices")).to eq([])
  end

  it "filters by status" do
    paid = create(:invoice, sponsor:, aasm_state: "paid_v2")
    manually_paid = create(:invoice, sponsor:, manually_marked_as_paid_at: 1.hour.ago)
    sent = create(:invoice, sponsor:)
    voided = create(:invoice, sponsor:, aasm_state: "void_v2")
    archived = create(:invoice, sponsor:, archived_at: 1.hour.ago)
    overdue = create(:invoice, sponsor:)
    overdue.update_column(:due_date, 1.day.ago)

    ids = ->(status) { list_invoices(status:).dig("structuredContent", "invoices").pluck("id") }

    expect(ids.call("paid")).to contain_exactly(paid.public_id, manually_paid.public_id)
    expect(ids.call("unpaid")).to contain_exactly(sent.public_id, overdue.public_id)
    expect(ids.call("overdue")).to contain_exactly(overdue.public_id)
    expect(ids.call("voided")).to contain_exactly(voided.public_id)
    expect(ids.call("archived")).to contain_exactly(archived.public_id)
    expect(list_invoices(status: "paid").dig("structuredContent", "invoices").pluck("status")).to contain_exactly("Deposited", "Paid")
  end

  it "pages through invoices" do
    invoices = 3.times.map { |i| create(:invoice, sponsor:, created_at: i.days.ago) }

    first_page = list_invoices(limit: 2)["structuredContent"]
    expect(first_page["invoices"].pluck("id")).to eq(invoices.first(2).map(&:public_id))
    expect(first_page).to include("has_more" => true, "next_offset" => 2)

    second_page = list_invoices(limit: 2, offset: 2)["structuredContent"]
    expect(second_page["invoices"].pluck("id")).to eq([invoices.last.public_id])
    expect(second_page["has_more"]).to be(false)
  end

  it "refuses organizations the user isn't on" do
    other = create(:event)
    create(:invoice, sponsor: create(:sponsor, event: other))

    result = call_tool("list_invoices", { organization_id: other.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "refuses even a transparent organization's invoices to non-members" do
    other = create(:event, is_public: true)

    result = call_tool("list_invoices", { organization_id: other.public_id })

    expect(result["isError"]).to be(true)
  end

  it "doesn't give admins their admin access" do
    user.update!(access_level: :admin)
    other = create(:event)

    result = call_tool("list_invoices", { organization_id: other.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "says when the organization doesn't exist" do
    result = call_tool("list_invoices", { organization_id: "org_nope" })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to start_with("Not found.")
  end
end
