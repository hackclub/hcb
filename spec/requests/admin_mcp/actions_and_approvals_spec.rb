# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP actions and approvals", type: :request do
  let(:user) { create(:user, :make_admin) }
  let(:event) { create(:event, :with_positive_balance, name: "Robotics Club") }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Agent") }
  let(:connection) { credentials.first }

  def sign_in(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def tool(name, token: credentials.last, **arguments)
    headers = {
      "Content-Type"  => "application/json",
      "Accept"        => "application/json, text/event-stream",
      "Authorization" => "Bearer #{token}",
    }
    body = { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }
    post "/admin/mcp", params: body.to_json, headers:
  end

  def run_tool(name, **arguments)
    tool(name, **arguments)
    expect(response).to have_http_status(:ok)
    result = response.parsed_body.fetch("result")
    expect(result.fetch("isError")).to(be(false), result.inspect)
    result.fetch("structuredContent")
  end

  def comment_action(content = "Verified against the ledger", **options)
    { action_name: "add_internal_comment", target_type: "Event", target_id: event.id, parameters: { content: }, **options }
  end

  def request_actions(actions, key: "review", reason: "Reconcile the ledger")
    run_tool("request_actions", actions:, idempotency_key: key, reason:)
  end

  it "adds an autonomous internal comment to a settled ledger item with no linked payment" do
    date = 1.day.ago
    id = Ledger::Item.insert_all!([{ memo: "Demo installment", datetime: date, amount_cents: 100, status: "settled", settled_at: date, ct_count: 1 }]).rows.sole.sole
    organization = create(:event)
    Ledger::Mapping.insert_all!([{ ledger_id: organization.ledger.id, ledger_item_id: id, on_primary_ledger: true }])
    transaction_id = CanonicalTransaction.insert_all!([{ memo: "Demo installment", date: date.to_date, amount_cents: 100, ledger_item_id: id }]).rows.sole.sole
    CanonicalEventMapping.insert_all!([{ canonical_transaction_id: transaction_id, event_id: organization.id }])
    actions = [{ action_name: "add_internal_comment", target_type: "ledger_item", target_id: id, parameters: { content: "Reviewed installment" } }]
    result = request_actions(actions)
    expect(result.fetch("items").sole).to include("status" => "succeeded")
    expect(Ledger::Item.find(id).comments.sole).to be_admin_only
  end

  it "executes each dashboard-supported approval using records in their demo review states" do
    source = create(:event)
    date = 1.day.ago
    item_id = Ledger::Item.insert_all!([{ memo: "Demo sponsorship", datetime: date, amount_cents: 100_000, status: "settled", settled_at: date, ct_count: 1 }]).rows.sole.sole
    Ledger::Mapping.insert_all!([{ ledger_id: source.ledger.id, ledger_item_id: item_id, on_primary_ledger: true }])
    create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    create(:governance_admin_transfer_limit, user:)
    check = IncreaseCheck.create!(event: source, user:, memo: "Demo workshop check", payment_for: "Workshop", amount: 4500,
                                  recipient_name: "Example Supplier", recipient_email: "vendor@example.com",
                                  address_line1: "123 Example Avenue", address_city: "San Francisco", address_state: "CA", address_zip: "94105")
    application = create(:event_application, aasm_state: "under_review")
    Contract::FiscalSponsorship.insert_all!([{ contractable_type: application.class.name, contractable_id: application.id, aasm_state: "pending", include_videos: false }])
    report = create(:reimbursement_report, event: source, aasm_state: "reimbursement_requested")
    create(:reimbursement_expense, report:, aasm_state: "approved", memo: "Workshop supplies", transaction_category_slug: "project-supplies")
    disbursement = create(:disbursement, source_event: source, aasm_state: "reviewing")
    ach = create(:ach_transfer, event: source, creator: user, payment_for: "Demo vendor bill")

    sign_in(user)
    {
      "cancel_check"                 => [check, "rejected"],
      "approve_event_application"    => [application, "approved"],
      "approve_reimbursement_report" => [report, "reimbursed"],
      "approve_disbursement"         => [disbursement, "pending"],
      "reject_ach_transfer"          => [ach, "rejected"],
    }.each do |name, (target, new_state)|
      result = request_actions([{ action_name: name, target_type: target.class.name, target_id: target.id }], key: name)
      expect(result).to include("status" => "pending")
      id = result.fetch("batch_id")
      if name == "cancel_check"
        get admin_mcp_approval_path(id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Cancel check $45.00 USD to Example Supplier")
        expect(run_tool("get_record", record_type: "increase_check", id: check.id)).to include("payment_for" => "Workshop")
      end
      post approve_admin_mcp_approval_path(id)
      item = connection.approval_batches.find(id).items.sole
      expect(item).to be_succeeded, "#{name}: #{item.error_message}"
      expect(target.reload.aasm_state).to eq(new_state)
    end
  end

  it "executes an internal comment once, reports its status, and lets its owner undo it from settings" do
    result = request_actions([comment_action])
    expect(result).to include("status" => "approved")
    expect(result.fetch("items").sole).to include("status" => "succeeded")
    comment = event.comments.sole
    expect(comment).to be_admin_only
    audit = connection.audit_logs.sole
    expect(audit).to have_attributes(target_id: comment.id, reversible: true, needed_approval: false, agent_reason: "Reconcile the ledger")
    expect(audit.after_state).to include("content" => comment.content)

    expect(request_actions([comment_action])).to eq(result)
    expect(connection.approval_batches.count).to eq(1)
    expect(event.comments.count).to eq(1)
    expect(run_tool("get_request_status", idempotency_key: "review")).to eq(result)
    expect(run_tool("get_request_status", batch_id: result.fetch("batch_id"))).to eq(result)

    sign_in(user)
    get admin_mcp_settings_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(admin_mcp_undo_audit_log_path(audit))
    post admin_mcp_undo_audit_log_path(audit)
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(event.comments).to be_empty
    expect(audit.reload).to have_attributes(undone_by_user: user, undone_at: be_present)
  end

  it "lets owners tighten policies, never loosen them, and rejects prohibited actions" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval", "create_disbursement" => "allow" })
    result = request_actions([comment_action])
    expect(result).to include("status" => "pending")
    expect(result.fetch("pending_reasons")).to eq(["Connection policy requires approval for add_internal_comment"])
    expect(event.comments).to be_empty

    destination = create(:event, name: "Electronics Club")
    action = { action_name: "create_disbursement", target_type: "event", target_id: event.id, parameters: { amount_cents: 12_500, event_id: destination.id, name: "Supplies" } }
    result = request_actions([action], key: "transfer")
    expect(result).to include("status" => "pending")
    expect(result.fetch("items").sole.fetch("summary")).to include("$125.00", "Electronics Club", "Robotics Club")
    expect(result.fetch("items").sole.fetch("pending_reasons")).to eq(["HCB requires approval for create_disbursement"])
    expect(Disbursement.where(source_event: event, event: destination)).to be_empty
    sign_in(user)
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response.body).to include(event_path(event), event_path(destination), "Source organization", "Destination organization", "does not release external funds immediately")
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_approved
    expect(Disbursement.where(source_event: event, event: destination).sole).to have_attributes(amount: 12_500)

    tool("request_actions", actions: [{ action_name: "impersonate_user" }], idempotency_key: "prohibited", reason: "Not permitted")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
    expect(connection.approval_batches.find_by(idempotency_key: "prohibited")).to be_nil
    tool("request_actions", actions: [{ action_name: "impersonate_user" }], idempotency_key: "transfer", reason: "Attempt to reuse a key")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
  end

  it "does not queue comment mail for autonomous internal comment creation or editing" do
    expect do
      request_actions([comment_action])
    end.not_to have_enqueued_mail(CommentMailer, :notification)
    comment = event.comments.sole
    expect do
      request_actions([{ action_name: "update_internal_comment", target_type: "Comment", target_id: comment.id, parameters: { content: "Revised" } }], key: "edit")
    end.not_to have_enqueued_mail(CommentMailer, :notification)
    expect(comment.reload.content).to eq("Revised")
  end

  it "links a human-authored comment edited by MCP and shows the audit change and approver" do
    comment = create(:comment, commentable: event, admin_only: true, content: "Human note")
    connection.update!(action_permissions: { "update_internal_comment" => "require_approval", "add_internal_comment" => "require_approval" })
    edit = request_actions([{ action_name: "update_internal_comment", target_type: "Comment", target_id: comment.id, parameters: { content: "Revised note" } }])
    reviewer = create(:user, :make_admin)
    sign_in(reviewer)
    post approve_admin_mcp_approval_path(edit.fetch("batch_id"))
    follow_up = request_actions([comment_action("Follow-up")], key: "follow-up")
    item = run_tool("get_record", record_type: "event", id: event.id).fetch("comments").find { |entry| entry["id"] == comment.id }
    expect(item).to include("edited_by_mcp" => true, "added_by_mcp" => false)
    get admin_mcp_approval_path(follow_up.fetch("batch_id"))
    expect(response.body).to include("Edited by MCP")

    sign_in(user)
    get admin_mcp_settings_path
    audit_table = Nokogiri::HTML(response.body).at_css('[aria-labelledby="audit-title"] table')
    expect(audit_table.text).to include("Human note → Revised note", "Approved by", reviewer.name, user.name, connection.name)
  end

  it "creates, implicitly unfreezes, and funds an organization in a two-step approval" do
    result = request_actions([
                               { action_name: "create_organization", parameters: { name: "Chained destination" } },
                               {
                                 action_name: "create_disbursement", target_type: "event", target_id: event.id,
                                 depends_on_index: 0, parameters: { destination_event_id: "$step.0.id", amount_cents: 500, name: "Startup funds" }
                               },
                             ])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    expect(batch).to be_pending
    sign_in(user)
    get admin_mcp_approval_path(batch)
    expect(response.body).to include('href="#action-0"', "Uses the organization created by", "Chained destination",
                                     "Creates and unfreezes the new organization so step 2 can fund it")
    post approve_admin_mcp_approval_path(batch)
    expect(batch.reload).to be_approved
    destination = Event.find_by!(name: "Chained destination")
    expect(batch.items.find_by!(position: 0).result.fetch("id")).to eq(destination.id)
    expect(batch.items.find_by!(position: 1)).to be_succeeded
    expect(Disbursement.find_by!(name: "Startup funds")).to have_attributes(event: destination, aasm_state: "reviewing")
    expect(destination).not_to be_financially_frozen
  end

  it "resolves both types of organization output references without bypassing an explicit financial freeze" do
    result = request_actions([
                               { action_name: "create_organization", parameters: { name: "Frozen destination", unfreeze: false } },
                               {
                                 action_name: "create_disbursement", target_type: "event", target_id: event.id,
                                 depends_on_index: 0, parameters: { destination_event_id: "$step.0.id", amount_cents: 500, name: "Startup funds" }
                               },
                               {
                                 action_name: "update_event_public_message", target_type: "event", target_id: "$step.0.id",
                                 parameters: { public_message: "Welcome" },
                               },
                             ])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(user)
    post approve_admin_mcp_approval_path(batch)
    expect(batch.reload).to be_partially_failed
    expect(batch.items.find_by!(position: 1).error_message).to include("financially frozen")
    expect(Disbursement.where(name: "Startup funds")).to be_empty
    expect(Event.find_by!(name: "Frozen destination")).to have_attributes(financially_frozen: true, public_message: "Welcome")
  end

  it "creates, explicitly unfreezes, and funds an organization in one approval" do
    result = request_actions([
                               { action_name: "create_organization", parameters: { name: "Funded destination" } },
                               { action_name: "unfreeze_organization", target_type: "event", target_id: "$step.0.id" },
                               {
                                 action_name: "create_disbursement", target_type: "event", target_id: event.id,
                                 depends_on_index: 1, parameters: { destination_event_id: "$step.0.id", amount_cents: 500, name: "Startup funds" },
                               },
                             ])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    expect(result.fetch("items").last.fetch("depends_on_positions")).to eq([0, 1])
    expect(batch).to be_pending
    sign_in(user)
    get admin_mcp_approval_path(batch)
    approval = Nokogiri::HTML(response.body).at_css("#action-2")
    expect(approval.css("a").count { |link| link.text == event.name }).to eq(1)
    expect(approval.text).to include("Requires action 2")
    post approve_admin_mcp_approval_path(batch)
    expect(batch.reload).to be_approved
    expect(batch.items.order(:position).pluck(:status)).to eq(%w[succeeded succeeded succeeded])
    destination = Event.find_by!(name: "Funded destination")
    expect(destination).not_to be_financially_frozen
    expect(Disbursement.find_by!(name: "Startup funds")).to have_attributes(event: destination, source_event: event, aasm_state: "reviewing")
    log = connection.audit_logs.find_by!(action_name: "create_disbursement")
    expect(log.before_state).to eq({})
    expect(log.after_state).to eq("status" => "reviewing", "amount_cents" => 500, "destination_event_id" => destination.id,
                                  "destination_event_name" => destination.name)
    get admin_mcp_settings_path
    expect(response.body).to include("Created disbursement: $5.00 USD to Funded destination (reviewing)")
  end

  it "allows approval-only internal contract comments only on scoped contracts" do
    application = create(:event_application)
    id = Contract::FiscalSponsorship.insert_all!([{
                                                   contractable_id: application.id, contractable_type: application.class.name, aasm_state: "pending", include_videos: false,
                                                 }]).rows.sole.sole
    contract = Contract.find(id)
    action = { action_name: "add_contract_comment", target_type: "contract", target_id: id, parameters: { content: "Staff contract note" } }
    connection.update!(scoped_records: { contract_ids: [id + 1] })
    tool("request_actions", actions: [action], idempotency_key: "blocked", reason: "Review")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
    expect(contract.comments).to be_empty

    connection.update!(scoped_records: { contract_ids: [id] })
    result = request_actions([action])
    expect(result.fetch("status")).to eq("pending")
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(contract.comments.reload.sole).to have_attributes(content: "Staff contract note", admin_only: true)
    expect(run_tool("get_record", record_type: "contract", id:).fetch("comments").sole).to include("added_by_mcp" => true)
  end

  it "defers Stripe-linked invoice mutations without changing invoice state when Stripe is unavailable" do
    allow(StripeService::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_admin_mcp_spec"))
    invoice = create(:invoice, total: 500, stripe_invoice_id: "in_linked_example")
    actions = %w[void_invoice mark_invoice_paid].map { |name| { action_name: name, target_type: "invoice", target_id: invoice.id } }
    result = request_actions(actions)
    expect(result.fetch("status")).to eq("pending")
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(invoice.reload).to have_attributes(aasm_state: "open_v2", manually_marked_as_paid_at: nil)
    expect(connection.audit_logs.pluck(:after_state).pluck("outcome")).to eq(%w[deferred_external_provider deferred_external_provider])
  end

  it "voids and records payment on separate unlinked invoices only after browser approval" do
    allow(StripeService::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_admin_mcp_spec"))
    unpaid = create(:invoice, total: 500, status: :open)
    paid_outside_stripe = create(:invoice, total: 700, status: :open)
    actions = [
      { action_name: "void_invoice", target_type: "invoice", target_id: unpaid.id },
      { action_name: "mark_invoice_paid", target_type: "invoice", target_id: paid_outside_stripe.id, parameters: { reason: "Received by check" } },
    ]
    result = request_actions(actions)
    expect(result.fetch("status")).to eq("pending")
    expect([unpaid.reload.aasm_state, paid_outside_stripe.reload.aasm_state]).to eq(%w[open_v2 open_v2])
    expect(Partners::Stripe::Invoices::Show).not_to receive(:new)
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))

    expect(unpaid.reload).to have_attributes(aasm_state: "void_v2", status: "void", voided_by: user, manually_marked_as_paid_at: nil)
    expect(paid_outside_stripe.reload).to have_attributes(aasm_state: "void_v2", status: "void", manually_marked_as_paid_user: user,
                                                          manually_marked_as_paid_reason: "Received by check")
    expect(paid_outside_stripe.state_text).to eq("Paid")
    expect(connection.approval_batches.find(result.fetch("batch_id")).items.map { |item| item.result.fetch("outcome") }).to eq(%w[executed executed])
    expect(connection.audit_logs.find_by!(action_name: "void_invoice")).to have_attributes(
      before_state: { "status" => "open_v2", "manually_marked_as_paid_at" => nil },
      after_state: { "status" => "void_v2", "manually_marked_as_paid_at" => nil }
    )
    expect(connection.audit_logs.find_by!(action_name: "mark_invoice_paid")).to have_attributes(
      before_state: { "status" => "open_v2", "manually_marked_as_paid_at" => nil },
      after_state: { "status" => "void_v2", "manually_marked_as_paid_at" => paid_outside_stripe.manually_marked_as_paid_at.iso8601 }
    )
  end

  it "rejects a disbursement only after browser approval" do
    disbursement = create(:disbursement, aasm_state: "reviewing")
    result = request_actions([{ action_name: "reject_disbursement", target_type: "disbursement", target_id: disbursement.id }])
    expect(disbursement.reload).to be_reviewing
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(disbursement.reload).to be_rejected
    expect(connection.audit_logs.sole).to have_attributes(action_name: "reject_disbursement", approved_by_user: user)
  end

  it "approves the existing Workspace and check deposit workflows without pretending to run unavailable providers" do
    organization = create(:event)
    workspace = GSuite.create!(event: organization, domain: "workshops.example.org")
    deposit_attributes = { event_id: organization.id, created_by_id: user.id, amount_cents: 5_000, increase_status: "manual_submission_required" }
    deposit_id = CheckDeposit.insert_all!([deposit_attributes]).rows.sole.sole
    workspace_action = { action_name: "approve_workspace", target_type: "GSuite", target_id: workspace.id }
    deposit_action = { action_name: "submit_check_deposit", target_type: "CheckDeposit", target_id: deposit_id }
    tool("request_actions", actions: [deposit_action], idempotency_key: "missing-id", reason: "Match the check")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
    result = request_actions([workspace_action, deposit_action.merge(parameters: { column_id: "chk_example" })])
    expect(result.fetch("status")).to eq("pending")
    sign_in(user)
    expect(GSuite::SetVerificationKeyJob).not_to receive(:perform_later)
    expect(ColumnService).not_to receive(:get)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(CheckDeposit.find(deposit_id)).to be_manual_submission_required
    expect(connection.audit_logs.pluck(:after_state).pluck("outcome")).to eq(%w[deferred_external_provider deferred_external_provider])
  end

  it "rejects forward output references and forged approval parameters" do
    tool("request_actions", actions: [comment_action(target_id: "$step.1.id")], idempotency_key: "invalid", reason: "Forward reference")
    expect(JSON.parse(response.parsed_body.dig("result", "content", 0, "text"))).to include("error" => "invalid_argument")
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    batch_id = request_actions([comment_action]).fetch("batch_id")
    sign_in(user)
    post approve_admin_mcp_approval_path(batch_id), params: { amount_cents: 1, items: [{ parameters: { content: "Forged" } }] }
    expect(response).to have_http_status(:unprocessable_content)
    expect(connection.approval_batches.find(batch_id)).to be_pending
    expect(event.comments).to be_empty
  end

  it "uses reviewer history for first-time risk and requires a high-risk confirmation" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    reviewer = create(:user, :make_admin)
    first = request_actions([comment_action], key: "first")
    sign_in(reviewer)
    post approve_admin_mcp_approval_path(first.fetch("batch_id"))
    second = request_actions([comment_action], key: "second")
    get admin_mcp_approval_path(second.fetch("batch_id"))
    expect(response.body).to include("Routine risk", "bg-info")
    sign_in(user)
    get admin_mcp_approval_path(second.fetch("batch_id"))
    expect(response.body).to include("Elevated risk", "First time approving this action type", "bg-warning")

    high_action = {
      action_name: "create_disbursement", target_type: "event", target_id: event.id,
      parameters: { destination_event_id: create(:event).id, amount_cents: 100_000, name: "Large transfer" },
    }
    high = request_actions([high_action], key: "high")
    get admin_mcp_approval_path(high.fetch("batch_id"))
    expect(response.body).to include("High risk", "bg-error")
    expect(Nokogiri::HTML(response.body).at_css('input[name="high_risk_confirmation"][required]')).to be_present
    post approve_admin_mcp_approval_path(high.fetch("batch_id"))
    expect(response).to have_http_status(:unprocessable_content)
    post approve_admin_mcp_approval_path(high.fetch("batch_id")), params: { high_risk_confirmation: "1" }
    expect(connection.approval_batches.find(high.fetch("batch_id"))).not_to be_pending
  end

  it "approves organization visibility and public message changes without granting prohibited capabilities" do
    sign_in(user)
    event.update!(public_message: "Current public message")
    %w[archive_organization update_event_public_message unarchive_organization].each do |action_name|
      parameters = action_name == "update_event_public_message" ? { public_message: "New public message" } : {}
      result = request_actions([{ action_name:, target_type: "event", target_id: event.id, parameters: }], key: action_name)
      expect(result).to include("status" => "pending")
      if action_name == "update_event_public_message"
        get admin_mcp_approval_path(result.fetch("batch_id"))
        expect(Nokogiri::HTML(response.body).at_css("#action-0 > dl").text).to include("Current public message", "New public message")
      end
      post approve_admin_mcp_approval_path(result.fetch("batch_id"))
      expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_approved
      expect(event.reload.hidden?).to eq(action_name != "unarchive_organization")
    end
    expect(event.public_message).to eq("New public message")
    %w[grant_admin change_access_level promote_user create_api_token create_user_session].each do |action_name|
      tool("request_actions", actions: [{ action_name: }], idempotency_key: action_name, reason: "Not permitted")
      expect(JSON.parse(response.parsed_body.dig("result", "content", 0, "text"))).to include("error" => "not_authorized")
    end
  end

  it "shows the first-time warning even on a high-risk ACH approval" do
    ach = create(:ach_transfer, event:)
    result = request_actions([{ action_name: "approve_ach_transfer", target_type: "ach_transfer", target_id: ach.id }])
    sign_in(create(:user, :make_admin))
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response.body).to include("High risk", "ACH transfer approval", "First time approving this action type")
  end

  it "schedules a pending ACH on its specified date after browser approval without sending it" do
    create(:governance_admin_transfer_limit, user:)
    ach = create(:ach_transfer, event:, scheduled_on: 30.days.from_now.to_date)
    result = request_actions([{ action_name: "approve_ach_transfer", target_type: "ach_transfer", target_id: ach.id }])
    expect(ach.reload).to be_pending
    sign_in(user)
    expect(ColumnService).not_to receive(:post)
    post approve_admin_mcp_approval_path(result.fetch("batch_id")), params: { high_risk_confirmation: "1" }

    expect(ach.reload).to have_attributes(aasm_state: "scheduled", processor: user)
    expect(connection.approval_batches.find(result.fetch("batch_id")).items.sole.result).to include("outcome" => "executed")
    expect(connection.audit_logs.sole).to have_attributes(before_state: { "status" => "pending" }, after_state: { "status" => "scheduled" })
  end

  it "records the recipient and role when the invitation is approved" do
    organization = create(:event)
    action = { action_name: "invite_user", target_type: "event", target_id: organization.id, parameters: { email: "workshop@example.com", role: "member" } }
    result = request_actions([action])
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_approved
    get admin_mcp_settings_path
    expect(response.body).to include("Invited workshop@example.com as member")
  end

  it "defers a wire without a live provider and does not mark the wire sent" do
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
      .to_return(status: 200, body: { country_code: "DE" }.to_json)
    wire = create(:wire, :pending, event:)
    result = request_actions([{ action_name: "send_wire", target_type: "wire", target_id: wire.id }])
    expect(result).to include("status" => "pending")
    sign_in(user)
    expect_any_instance_of(Wire).not_to receive(:send_wire!)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    item = connection.approval_batches.find(result.fetch("batch_id")).items.sole
    expect(item.result).to include("outcome" => "deferred_external_provider")
    expect(wire.reload).to be_pending
  end

  it "requires a signed-in superadmin to approve a transfer limit increase without altering account access" do
    user.update!(access_level: :superadmin)
    target = create(:user, :make_admin)
    result = request_actions([{ action_name: "update_transfer_limit", target_type: "user", target_id: target.id, parameters: { amount_cents: 500_000 } }])
    expect(result).to include("status" => "pending")
    sign_in(create(:user, :make_admin))
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_pending
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_approved
    expect(Governance::Admin::Transfer::Limit.find_by!(user: target).amount_cents).to eq(500_000)
    expect(target.reload).not_to be_locked
  end

  it "rechecks preconditions and skips only the failed item's dependents" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    result = request_actions([
                               comment_action(""),
                               comment_action("Dependent", depends_on_index: 0),
                               comment_action("Independent"),
                             ])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    reviewer = create(:user, :make_admin)
    sign_in(reviewer)
    get admin_mcp_approval_path(batch)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('href="#action-0"')
    post approve_admin_mcp_approval_path(batch)
    expect(response).to redirect_to(admin_mcp_approval_path(batch))
    expect(batch.reload).to have_attributes(status: "partially_failed", approved_by_user: reviewer)
    expect(batch.items.order(:position).pluck(:status)).to eq(%w[failed skipped_dependency succeeded])
    expect(event.comments.sole.content).to eq("Independent")
    expect(connection.audit_logs.sole).to have_attributes(needed_approval: true, approved_by_user: reviewer, user:)
  end

  it "separates the escaped agent claim from live HCB state with provenance and supports rejection" do
    request_actions([comment_action("Earlier MCP comment")], key: "earlier")
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    result = request_actions([comment_action("Proposed")], reason: "<b>Agent says all is well</b>")
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(user)
    get admin_mcp_approval_path(batch)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('[aria-labelledby="risk-title"]').text).to include("Elevated risk")
    claim = page.at_css('[aria-labelledby="claim-title"]')
    expect(claim.text).to include("Agent's claim (untrusted)", "<b>Agent says all is well</b>")
    expect(claim.at_css("b")).to be_nil
    expect(page.at_css('[aria-labelledby="live-title"]').text).to include("HCB live record state", "Earlier MCP comment", "Added by MCP")
    post reject_admin_mcp_approval_path(batch), params: { rejection_reason: "Not needed" }
    expect(batch.reload).to be_rejected
    expect(batch.items.sole).to be_rejected
    expect(run_tool("get_request_status", batch_id: batch.id)).to include("rejection_reason" => "Not needed", "decided_at" => be_present)
  end

  it "audits tag provenance and reverses an added tag" do
    item = create(:ledger_item, :with_primary_ledger)
    tag = create(:tag, event: item.primary_ledger.event, label: "Review")
    action = { action_name: "add_tag", target_type: "Ledger::Item", target_id: item.id, parameters: { tag_id: tag.id } }
    expect(request_actions([action]).fetch("items").sole).to include("status" => "succeeded")
    expect(item.tags).to include(tag)
    connection.update!(action_permissions: { "remove_tag" => "require_approval" })
    result = request_actions([action.merge(action_name: "remove_tag")], key: "remove")
    sign_in(user)
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response.body).to include("Review", "Added by MCP")
    post admin_mcp_undo_audit_log_path(connection.audit_logs.sole)
    expect(item.tags.reload).to be_empty
  end

  it "restores the original tag timestamp and MCP marker after undoing a removal" do
    item = create(:ledger_item, :with_primary_ledger)
    tag = create(:tag, event: item.primary_ledger.event, label: "Review")
    action = { action_name: "add_tag", target_type: "Ledger::Item", target_id: item.id, parameters: { tag_id: tag.id } }
    request_actions([action])
    timestamp = item.ledger_item_tags.find_by!(tag:).created_at
    request_actions([action.merge(action_name: "remove_tag")], key: "remove")
    expect(item.ledger_item_tags.reload).to be_empty
    log = connection.audit_logs.find_by!(action_name: "remove_tag")
    expect(log.before_state).to include("tagged_at" => timestamp.iso8601(6), "added_by_mcp" => true)

    sign_in(user)
    post admin_mcp_undo_audit_log_path(log)
    expect(item.ledger_item_tags.reload.sole.created_at).to eq(timestamp)
    connection.update!(action_permissions: { "remove_tag" => "require_approval" })
    pending = request_actions([action.merge(action_name: "remove_tag")], key: "pending")
    get admin_mcp_approval_path(pending.fetch("batch_id"))
    expect(response.body).to include("Review", "Added by MCP")

    code = create(:hcb_code, ledger_item: item)
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    pending_comment = request_actions([comment_action(target_type: "HcbCode", target_id: code.id)], key: "comment")
    get admin_mcp_approval_path(pending_comment.fetch("batch_id"))
    expect(response.body).to include("Review", "Added by MCP")
  end

  it "restores edited and deleted internal comments, but never edits a public comment" do
    comment = create(:comment, commentable: event, admin_only: true, content: "Original")
    edit = { action_name: "update_internal_comment", target_type: "Comment", target_id: comment.id, parameters: { content: "Revised" } }
    edit_result = request_actions([edit], key: "edit").fetch("items").sole
    expect(edit_result).to include("status" => "succeeded")
    expect(comment.reload.content).to eq("Revised")
    sign_in(user)
    post admin_mcp_undo_audit_log_path(edit_result.dig("result", "audit_log_id"))
    expect(comment.reload.content).to eq("Original")

    delete = edit.except(:parameters).merge(action_name: "delete_internal_comment")
    delete_result = request_actions([delete], key: "delete").fetch("items").sole
    expect(delete_result).to include("status" => "succeeded")
    expect(Comment.exists?(comment.id)).to be(false)
    post admin_mcp_undo_audit_log_path(delete_result.dig("result", "audit_log_id"))
    expect(comment.reload.content).to eq("Original")

    comment.update!(admin_only: false)
    tool("request_actions", actions: [edit], idempotency_key: "public", reason: "Editing a public comment is prohibited")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
  end

  it "approves a sensitive field request in the browser without rendering the value on the approval page" do
    user.update!(birthday: Date.new(2000, 2, 1))
    result = run_tool("request_sensitive_data_access", record_type: "user", id: user.id, fields: ["birthday"], reason: "Check the profile", idempotency_key: "birthday")
    sign_in(user)
    get result.fetch("approval_url")
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css("#action-0 h3").text).to include("Read birthday")
    expect(response.body).not_to include("2000-02-01")
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    audit = connection.audit_logs.find_by!(action_name: "approve_sensitive_data_access")
    expect(audit).to have_attributes(approved_by_user: user, needed_approval: true, target_id: user.id, metadata: { "fields" => ["birthday"] })
    expect(audit.to_json).not_to include("2000-02-01")
    expect(connection.audit_logs.exists?(action_name: "get_sensitive_data")).to be(false)
    expect(run_tool("get_sensitive_data", batch_id: result.fetch("batch_id")).fetch("fields")).to eq("birthday" => "2000-02-01")
    expect(connection.audit_logs.exists?(action_name: "get_sensitive_data")).to be(true)
  end

  it "undoes a comment deletion, edit, and creation in reverse order" do
    organization = create(:event)
    add = request_actions([{ action_name: "add_internal_comment", target_type: "event", target_id: organization.id, parameters: { content: "Original" } }], key: "add").fetch("items").sole
    id = add.dig("result", "id")
    edit = { action_name: "update_internal_comment", target_type: "Comment", target_id: id, parameters: { content: "Revised" } }
    edited = request_actions([edit], key: "edit").fetch("items").sole
    deleted = request_actions([edit.except(:parameters).merge(action_name: "delete_internal_comment")], key: "delete").fetch("items").sole
    sign_in(user)
    get admin_mcp_settings_path
    expect(response.body).to include("Added comment: Original", "Edited comment: Original → Revised", "Deleted comment: Revised")
    [deleted, edited, add].zip(["Revised", "Original", nil]).each do |item, content|
      log = connection.audit_logs.find(item.dig("result", "audit_log_id"))
      post admin_mcp_undo_audit_log_path(log)
      expect(log.reload.undone_at).to be_present
      expect(Comment.find_by(id:)&.content).to eq(content)
    end
  end

  it "checks scopes and ownership, and disconnects a token and its pending batch" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" }, scoped_records: { event_ids: [event.id] })
    tool("request_actions", actions: [comment_action.merge(target_id: create(:event).id)], idempotency_key: "outside", reason: "Out of scope")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
    result = request_actions([comment_action])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(create(:user))
    get admin_mcp_approval_path(batch)
    expect(response).to have_http_status(:redirect)
    expect(response.body).not_to include("Reconcile the ledger")
    sign_in(user)
    post admin_mcp_disconnect_connection_path(connection)
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(batch.reload).to be_canceled
    expect(batch.items.sole).to be_canceled
    tool("get_request_status", batch_id: batch.id)
    expect(response).to have_http_status(:unauthorized)
    _, other_token = AdminMcp::Connection.generate_for(user:, name: "Other agent")
    canceled = run_tool("get_request_status", batch_id: batch.id, token: other_token)
    expect(canceled.fetch("status")).to eq("canceled")
    expect(canceled.fetch("items").sole).to include("error_message" => "Agent connection disconnected")
    _, outsider_token = AdminMcp::Connection.generate_for(user: create(:user, :make_admin), name: "Separate owner")
    tool("get_request_status", batch_id: batch.id, token: outsider_token)
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
  end

  it "displays a new token once, updates permissions, and shows capability gap telemetry" do
    expect(run_tool("report_capability_gap", goal: "Close the books", missing_capability: "Export CSV", workaround_attempted: "SQL", sequence_id: "seq")).to eq("recorded" => true)
    log = connection.tool_call_logs.sole
    expect(log.sequence_id).to eq("seq")
    expect(log.metadata).to include("capability_gap" => true, "goal" => "Close the books", "missing_capability" => "Export CSV", "workaround_attempted" => "SQL")
    tool("get_request_status")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)

    sign_in(user)
    post admin_mcp_connections_path, params: { connection: { name: "Temporary agent" } }
    expect(response).to have_http_status(:created)
    token = response.body[/hcb_amcp_[0-9a-f]{64}/]
    expect(token).to be_present
    new_connection = AdminMcp::Connection.authenticate(token)
    expect(new_connection).to have_attributes(name: "Temporary agent", user:)
    expect(response.headers["Cache-Control"]).to include("no-store")
    get admin_mcp_settings_path
    expect(response.body).to include("Export CSV")
    expect(response.body).not_to include(token)
    patch admin_mcp_connection_path(new_connection), params: { connection: { pretend_is_not_admin: "1", action_permissions: '{"add_tag":"block"}', scoped_records: '{"event_ids":[1]}' } }
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(new_connection.reload).to have_attributes(pretend_is_not_admin: true, action_permissions: { "add_tag" => "block" }, scoped_records: { "event_ids" => [1] })
  end
end
