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
    older = create(:invoice, sponsor:, item_amount: 10_000, item_description: "Gold sponsorship", due_date: 10.days.from_now, created_at: 2.days.ago)
    newer = create(:invoice, sponsor:, item_amount: 5_000, aasm_state: "paid_v2", payout_creation_queued_at: 1.day.ago)
    create(:invoice, sponsor: create(:sponsor)) # another organization's

    result = list_invoices

    expect(result["isError"]).to be_falsey
    content = result["structuredContent"]
    expect(content["organization"]).to include("id" => event.public_id)
    expect(content["invoices"].pluck("id")).to eq([newer.public_id, older.public_id])
    expect(content["invoices"].last).to include(
      "status"            => "unpaid",
      "status_label"      => "Sent",
      "sponsor_name"      => "Acme Corp",
      "description"       => "Gold sponsorship",
      "amount_cents"      => 10_000,
      "outstanding_cents" => 10_000,
      "due_date"          => older.due_date.to_date.iso8601,
      "transaction_id"    => older.ledger_item.public_id,
      "url"               => Rails.application.routes.url_helpers.invoice_url(older)
    )
    expect(content["invoices"].first).to include("status" => "paid", "status_label" => "Deposited", "paid_at" => newer.payout_creation_queued_at.iso8601)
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
    refunded = create(:invoice, sponsor:, aasm_state: "refunded_v2")
    archived = create(:invoice, sponsor:, archived_at: 1.hour.ago)
    overdue = create(:invoice, sponsor:)
    overdue.update_column(:due_date, 1.day.ago)

    ids = ->(status) { list_invoices(status:).dig("structuredContent", "invoices").pluck("id") }

    expect(ids.call("paid")).to contain_exactly(paid.public_id, manually_paid.public_id)
    expect(ids.call("unpaid")).to contain_exactly(sent.public_id, overdue.public_id)
    expect(ids.call("overdue")).to contain_exactly(overdue.public_id)
    expect(ids.call("voided")).to contain_exactly(voided.public_id)
    expect(ids.call("refunded")).to contain_exactly(refunded.public_id)
    expect(ids.call("archived")).to contain_exactly(archived.public_id)
  end

  it "gives each invoice a status that finds it when used as the filter" do
    unpaid = { due_date: 10.days.from_now }
    invoices = {
      create(:invoice, sponsor:, aasm_state: "paid_v2")                                             => ["paid", "Deposited"],
      create(:invoice, sponsor:, aasm_state: "void_v2", manually_marked_as_paid_at: 1.hour.ago)     => ["paid", "Paid"],
      create(:invoice, sponsor:, aasm_state: "refunded_v2", manually_marked_as_paid_at: 1.hour.ago) => ["paid", "Paid"],
      create(:invoice, sponsor:, **unpaid)                                                          => ["unpaid", "Sent"],
      create(:invoice, sponsor:, due_date: 1.day.from_now)                                          => ["unpaid", "Due soon"],
      create(:invoice, sponsor:).tap { |invoice| invoice.update_column(:due_date, 1.day.ago) }      => ["overdue", "Overdue"],
      create(:invoice, sponsor:, aasm_state: "void_v2", archived_at: 1.hour.ago)                    => ["voided", "Voided"],
      create(:invoice, sponsor:, aasm_state: "refunded_v2", archived_at: 1.hour.ago)                => ["refunded", "Refunded"],
      create(:invoice, sponsor:, archived_at: 1.hour.ago, **unpaid)                                 => ["archived", "Archived"],
    }.transform_keys(&:public_id)

    listed = list_invoices.dig("structuredContent", "invoices")

    expect(listed.to_h { |invoice| [invoice["id"], invoice.values_at("status", "status_label")] }).to eq(invoices)
    listed.each do |invoice|
      found = list_invoices(status: invoice["status"]).dig("structuredContent", "invoices")
      expect(found.pluck("id")).to include(invoice["id"])
    end
  end

  it "only counts unpaid and overdue invoices as outstanding, whatever Stripe says is due" do
    stripe = { sponsor:, item_amount: 10_000, amount_due: 10_000, due_date: 10.days.from_now }
    unpaid = create(:invoice, **stripe)
    overdue = create(:invoice, **stripe).tap { |invoice| invoice.update_column(:due_date, 1.day.ago) }
    paid = create(:invoice, **stripe, amount_paid: 10_000, aasm_state: "paid_v2")
    # Marking an invoice as paid by hand voids it on Stripe
    manually_paid = create(:invoice, **stripe, amount_paid: 0, aasm_state: "void_v2", manually_marked_as_paid_at: 1.hour.ago)
    voided = create(:invoice, **stripe, aasm_state: "void_v2")
    archived = create(:invoice, **stripe, archived_at: 1.hour.ago)

    invoices = list_invoices.dig("structuredContent", "invoices")

    expect(invoices.pluck("amount_cents").uniq).to eq([10_000])
    expect(invoices.to_h { |invoice| invoice.values_at("id", "outstanding_cents") }).to eq(
      unpaid.public_id        => 10_000,
      overdue.public_id       => 10_000,
      paid.public_id          => 0,
      manually_paid.public_id => 0,
      voided.public_id        => 0,
      archived.public_id      => 0
    )
    expect(invoices.flat_map(&:keys)).not_to include("amount_due_cents", "amount_paid_cents")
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
