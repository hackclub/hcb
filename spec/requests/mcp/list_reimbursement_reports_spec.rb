# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP reimbursement report tools", type: :request do
  let(:user) { create(:user, full_name: "Ada Lovelace") }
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

  def create_report(user: self.user, event: self.event, **attributes)
    create(:reimbursement_report, user:, event:, inviter: user, **attributes)
  end

  describe "list_reimbursement_reports" do
    def list_reports(arguments = {})
      call_tool("list_reimbursement_reports", arguments)
    end

    it "lists the reports you created, across organizations, newest first" do
      other_event = create(:event, name: "Other Org") # not a member
      older = create_report(name: "Older", created_at: 2.days.ago)
      newer = create_report(event: other_event, name: "Newer", created_at: 1.day.ago)
      create(:reimbursement_expense, report: newer, value: 12.34)
      create_report(user: create(:user)) # someone else's

      result = list_reports

      expect(result["isError"]).to be_falsey
      reports = result.dig("structuredContent", "reimbursement_reports")
      expect(reports.pluck("id")).to eq([newer.public_id, older.public_id])
      expect(reports.first).to include(
        "name"         => "Newer",
        "status"       => "draft",
        "status_label" => "Draft",
        "currency"     => "USD",
        "amount_cents" => 1234,
        "amount"       => "$12.34",
        "creator"      => { "slug" => user.slug, "name" => "Ada Lovelace" },
        "organization" => { "id" => other_event.public_id, "name" => "Other Org" },
        "url"          => Rails.application.routes.url_helpers.reimbursement_report_url(newer)
      )
      expect(result.dig("structuredContent", "has_more")).to be(false)
    end

    it "lists an organization's reports, by anyone on it, filtered by status" do
      teammate = create(:user, full_name: "Grace Hopper")
      create(:organizer_position, user: teammate, event:)
      submitted = create_report(user: teammate, name: "Hackathon pizza")
      submitted.update_columns(aasm_state: "submitted", submitted_at: Time.current)
      create_report(name: "My draft")
      create_report(event: create(:event)) # another org's

      reports = list_reports(organization_id: event.public_id).dig("structuredContent", "reimbursement_reports")
      expect(reports.pluck("name")).to contain_exactly("Hackathon pizza", "My draft")

      result = list_reports(organization_id: event.slug, status: "submitted")
      expect(result.dig("structuredContent", "organization", "id")).to eq(event.public_id)
      expect(result.dig("structuredContent", "reimbursement_reports")).to contain_exactly(
        hash_including("id" => submitted.public_id, "status" => "submitted", "status_label" => "Review Requested",
                       "creator" => { "slug" => teammate.slug, "name" => "Grace Hopper" }, "submitted_at" => be_present)
      )
    end

    it "lists your own reports in one organization with the mine scope" do
      mine = create_report(name: "Mine here")
      create_report(event: create(:event), name: "Mine elsewhere")
      create_report(user: create(:user), name: "Someone else's")

      result = list_reports(organization_id: event.public_id, scope: "mine")

      expect(result.dig("structuredContent", "reimbursement_reports").pluck("id")).to eq([mine.public_id])
    end

    it "lists the reports waiting on your review with the to_review scope" do
      reviewed_event = create(:event, name: "Reviewed Org")
      other_event = create(:event, name: "Other Reviewed Org")
      [reviewed_event, other_event].each { |managed| create(:organizer_position, user:, event: managed, role: :manager) }
      other_manager = create(:user)
      create(:organizer_position, user: other_manager, event: reviewed_event, role: :manager)
      author = create(:user)

      create_report(user: author, event: reviewed_event, name: "Assigned to me", reviewer: user, aasm_state: "submitted", created_at: 1.day.ago)
      create_report(user: author, event: reviewed_event, name: "Unassigned", aasm_state: "submitted", created_at: 2.days.ago)
      create_report(user: author, event: other_event, name: "Unassigned elsewhere", aasm_state: "submitted", created_at: 3.days.ago)
      create_report(user: author, event: reviewed_event, name: "Assigned to someone else", reviewer: other_manager, aasm_state: "submitted")
      create_report(user: author, event: reviewed_event, name: "Not submitted")
      create_report(event: reviewed_event, name: "My own", aasm_state: "submitted")

      names = ->(**arguments) { list_reports(scope: "to_review", **arguments).dig("structuredContent", "reimbursement_reports").pluck("name") }

      expect(names.call).to eq(["Assigned to me", "Unassigned", "Unassigned elsewhere"])
      expect(names.call(status: "submitted")).to eq(["Assigned to me", "Unassigned", "Unassigned elsewhere"])
      expect(names.call(organization_id: reviewed_event.public_id)).to eq(["Assigned to me", "Unassigned"])
    end

    it "leaves out reports assigned to you in an organization you've left, without shortening a page" do
      left_event = create(:event)
      managed_event = create(:event)
      position = create(:organizer_position, user:, event: left_event, role: :manager)
      create(:organizer_position, user:, event: managed_event, role: :manager)
      author = create(:user)
      create_report(user: author, event: left_event, name: "Can't see", reviewer: user, aasm_state: "submitted", created_at: 1.day.ago)
      create_report(user: author, event: managed_event, name: "Can see", reviewer: user, aasm_state: "submitted", created_at: 2.days.ago)
      position.destroy!

      result = list_reports(scope: "to_review", limit: 1)["structuredContent"]

      expect(result["reimbursement_reports"].pluck("name")).to eq(["Can see"])
      expect(result["has_more"]).to be(false)
    end

    it "refuses scopes that don't fit the other arguments" do
      result = list_reports(scope: "organization")
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("The organization scope needs an organization_id.")

      result = list_reports(scope: "to_review", status: "draft")
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq('Reports to review are always submitted; leave out status, or use "submitted".')

      result = list_reports(scope: "everyone")
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("/scope")
    end

    it "lists a draft that has no organization yet" do
      report = create_report(event: nil, name: "Emailed receipt")

      reports = list_reports.dig("structuredContent", "reimbursement_reports")

      expect(reports).to contain_exactly(hash_including("id" => report.public_id, "name" => "Emailed receipt", "status" => "draft", "amount_cents" => 0))
      expect(reports.first).not_to have_key("organization")
      expect(call_tool("get_reimbursement_report", { report_id: report.public_id })["structuredContent"]).to include("name" => "Emailed receipt", "expenses" => [])
    end

    it "refuses an organization whose plan has reimbursements off, except for your own reports there" do
      event = create(:event, plan_type: Event::Plan::CardsOnly)
      create(:organizer_position, user:, event:)
      own = create_report(event:)

      result = list_reports(organization_id: event.public_id)
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")

      result = list_reports(organization_id: event.public_id, scope: "mine")
      expect(result.dig("structuredContent", "reimbursement_reports").pluck("id")).to eq([own.public_id])
    end

    it "refuses an unknown status" do
      result = list_reports(status: "paid")

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("/status")
    end

    it "pages through reports" do
      3.times { |i| create_report(name: "Report #{i}", created_at: i.days.ago) }

      first = list_reports(limit: 2)["structuredContent"]
      expect(first["reimbursement_reports"].pluck("name")).to eq(["Report 0", "Report 1"])
      expect(first).to include("has_more" => true, "next_offset" => 2)

      second = list_reports(limit: 2, offset: 2)["structuredContent"]
      expect(second["reimbursement_reports"].pluck("name")).to eq(["Report 2"])
      expect(second["has_more"]).to be(false)
      expect(second).not_to have_key("next_offset")
    end

    it "refuses an organization you're not on, even for admins" do
      other_event = create(:event)
      create_report(user: create(:user), event: other_event)

      result = list_reports(organization_id: other_event.public_id)
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")

      user.update!(access_level: :admin)
      expect(list_reports(organization_id: other_event.public_id)["isError"]).to be(true)
    end

    it "says when the organization doesn't exist" do
      result = list_reports(organization_id: "org_nope")

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to start_with("Not found")
    end

    it "loads each report's associations up front" do
      create_report
      list_reports(organization_id: event.public_id) # warm up
      baseline = count_queries { list_reports(organization_id: event.public_id) }

      3.times { create_report(user: create(:user)).tap { |report| create(:reimbursement_expense, report:) } }
      expect(count_queries { list_reports(organization_id: event.public_id) }).to eq(baseline)
    end
  end

  describe "get_reimbursement_report" do
    def get_report(report_id)
      call_tool("get_reimbursement_report", { report_id: })
    end

    let(:payout_method) do
      create(:legal_entity_payout_method, legal_entity: create(:legal_entity), details: create(:ach_transfer_payout_method_details, account_number: "998877665", routing_number: "021000021"))
    end
    let(:report) { create_report(name: "Hackathon supplies", legal_entity_payout_method: payout_method, maximum_amount_cents: 5_000) }

    it "returns the report and its expenses, without payout details" do
      with_receipt = create(:reimbursement_expense, report:, memo: "Pizza", value: 25.00, transaction_category_slug: "food-fun")
      Receipt.create!(receiptable: with_receipt, user:, file: fixture_file_upload("receipt.png", "image/png"), upload_method: :api)
      with_receipt.update_columns(aasm_state: "approved")
      create(:reimbursement_expense, report:, memo: "Drive to venue", value: 10, type: "Reimbursement::Expense::Mileage")

      result = get_report(report.public_id)

      expect(result["isError"]).to be_falsey
      content = result["structuredContent"]
      expect(content).to include(
        "id"                        => report.public_id,
        "name"                      => "Hackathon supplies",
        "maximum_amount_cents"      => 5_000,
        "amount_to_reimburse_cents" => 2_500,
        "amount_to_reimburse"       => "$25.00",
        "organization"              => { "id" => event.public_id, "name" => "Hack Club HQ" }
      )
      expect(content["expenses"]).to match([
                                             hash_including("memo" => "Pizza", "type" => "standard", "amount_cents" => 2_500, "status" => "approved",
                                                            "has_receipt" => true, "receipt_count" => 1, "category" => hash_including("slug" => "food-fun")),
                                             hash_including("memo" => "Drive to venue", "type" => "mileage", "miles" => 10.0, "status" => "pending",
                                                            "has_receipt" => false, "receipt_count" => 0),
                                           ])
      expect(content).not_to have_key("payout_method")
      expect(response.body).not_to include("998877665", "021000021")
    end

    # The approved $60.00 is capped at $50.00; the $5.00 that's still pending isn't paid.
    %w[reimbursement_requested reimbursed].each do |state|
      it "caps a #{state} report's amount at its maximum, as the list does" do
        create(:reimbursement_expense, report:, value: 60).update_columns(aasm_state: "approved")
        create(:reimbursement_expense, report:, value: 5)
        report.update_columns(aasm_state: state)
        if state == "reimbursed"
          create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) # the holding's organization
          Reimbursement::PayoutHolding.create!(report:, amount_cents: 5_000)
        end

        content = get_report(report.public_id)["structuredContent"]
        listed = call_tool("list_reimbursement_reports").dig("structuredContent", "reimbursement_reports").sole

        expect(content).to include("status" => state, "amount_cents" => 5_000, "amount" => "$50.00", "amount_to_reimburse_cents" => 5_000, "amount_to_reimburse" => "$50.00")
        expect(listed).to include("status" => state, "amount_cents" => 5_000, "amount" => "$50.00")
      end
    end

    it "gives a non-USD report's amounts in its currency, without the cap" do
      report = create_report(currency: "EUR", maximum_amount_cents: 5_000)
      create(:reimbursement_expense, report:, value: 60).update_columns(aasm_state: "approved")
      report.update_columns(aasm_state: "reimbursement_requested")

      content = get_report(report.public_id)["structuredContent"]
      listed = call_tool("list_reimbursement_reports").dig("structuredContent", "reimbursement_reports").sole

      expect(content).to include("currency" => "EUR", "amount_cents" => 6_000, "amount" => "€60.00", "amount_to_reimburse_cents" => 6_000, "amount_to_reimburse" => "€60.00")
      expect(content["expenses"].sole).to include("currency" => "EUR", "amount_cents" => 6_000, "amount" => "€60.00")
      expect(listed).to include("currency" => "EUR", "amount_cents" => 6_000, "amount" => "€60.00")
    end

    it "lists a fee in USD, without counting it in the amounts" do
      report = create_report(currency: "EUR")
      create(:reimbursement_expense, report:, memo: "Hotel", value: 20).update_columns(aasm_state: "approved")
      create(:reimbursement_expense, report:, memo: "Wise fee", value: 1.5, type: "Reimbursement::Expense::Fee").update_columns(aasm_state: "approved")

      content = get_report(report.public_id)["structuredContent"]

      expect(content).to include("amount_cents" => 2_000, "amount_to_reimburse_cents" => 2_000)
      expect(content["expenses"].last).to include("memo" => "Wise fee", "type" => "fee", "currency" => "USD", "amount_cents" => 150, "amount" => "$1.50",
                                                  "status" => "approved", "category" => hash_including("slug" => "bank-fees"))
    end

    it "gives an approved expense on a rejected report one status, rejected" do
      create(:reimbursement_expense, report:).update_columns(aasm_state: "approved")
      report.update_columns(aasm_state: "rejected")

      expense = get_report(report.public_id).dig("structuredContent", "expenses").sole

      expect(expense["status"]).to eq("rejected")
      expect(expense).not_to have_key("approved")
    end

    it "shows a teammate's report to a reader" do
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader)
      reader_token = create(:api_token, user: reader, scopes: "mcp")

      result = call_tool("get_reimbursement_report", { report_id: report.public_id }, token: reader_token)

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include("id" => report.public_id, "name" => "Hackathon supplies", "creator" => { "slug" => user.slug, "name" => "Ada Lovelace" })
    end

    it "takes the ID from the report's URL" do
      expect(get_report(report.hashid).dig("structuredContent", "id")).to eq(report.public_id)
    end

    it "shows your own report on an organization you're not on" do
      own = create_report(event: create(:event))

      expect(get_report(own.public_id)["isError"]).to be_falsey
    end

    it "refuses someone else's report on an organization you're not on, even for admins" do
      other = create_report(user: create(:user), event: create(:event))

      result = get_report(other.public_id)
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")

      user.update!(access_level: :admin)
      expect(get_report(other.public_id)["isError"]).to be(true)
    end

    it "says when the report doesn't exist" do
      result = get_report("rmr_nope")

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to start_with("Not found")
      expect(get_report("nope")["isError"]).to be(true)
    end
  end

  def count_queries(&block)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end
end
