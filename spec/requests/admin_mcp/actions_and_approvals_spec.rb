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

  it "reviews and applies document metadata, archive, restore and deletion" do
    document = Document.create!(event:, user:, name: "Handbook", file: fixture_file_upload("receipt.png", "image/png"))
    expect(AdminMcp::ActionRegistry.classify("update_document")).to eq(:requires_approval)
    sign_in(user)
    approve_dashboard_action("update_document", document, name: "New handbook", category: "forms") do |review|
      expect(review.at_css("section[aria-label='Current action state']").text).to include("Handbook")
      expect(review.at_css("a[href$='#{document_path(document)}']")).to be_present
      expect(document.reload.name).to eq("Handbook")
    end
    expect(document.reload).to have_attributes(name: "New handbook", category: "forms")
    approve_dashboard_action("archive_document", document)
    expect(document.reload).to be_archived
    approve_dashboard_action("unarchive_document", document)
    expect(document.reload).to be_active
    approve_dashboard_action("delete_document", document)
    expect(Document.exists?(document.id)).to be(false)
  end

  it "reviews expense reassignment and records the destination payee and amount" do
    source = create(:reimbursement_report, event:)
    destination = create(:reimbursement_report, event:)
    expense = create(:reimbursement_expense, report: source, aasm_state: "approved", approved_by: user)
    sign_in(user)
    approve_dashboard_action("move_reimbursement_expense", expense, report_id: destination.id) do |review|
      expect(review.at_css("a[href$='#{reimbursement_report_path(source)}']")).to be_present
      expect(review.at_css("section[aria-label='Current action state']").text).to include("approved")
      expect(expense.reload.report).to eq(source)
    end
    expect(expense.reload).to have_attributes(report: destination, aasm_state: "pending", approved_by_id: nil)
    expect(connection.audit_logs.find_by!(action_name: "move_reimbursement_expense").after_state).to include(
      "audit_recipient" => destination.user.name, "audit_amount_cents" => expense.amount_cents
    )
  end

  it "does not allow moving an expense across a scoped organization boundary" do
    source = create(:reimbursement_report, event:)
    destination = create(:reimbursement_report, event: create(:event))
    expense = create(:reimbursement_expense, report: source)
    connection.update!(scoped_records: { event_ids: [event.id] })

    expect do
      tool("request_actions", idempotency_key: "outside-scope", reason: "Verify scope", actions: [
             { action_name: "move_reimbursement_expense", target_type: expense.class.name, target_id: expense.id, parameters: { report_id: destination.id } },
           ])
    end.not_to change(AdminMcp::ApprovalBatch, :count)
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
    expect(expense.reload.report).to eq(source)
  end

  it "updates one-time donors and queues a receipt addressed to the reviewed recipient" do
    attributes = {
      event_id: event.id, aasm_state: "deposited", amount: 5000,
      stripe_payment_intent_id: "pi_admin_mcp_demo", name: "Example Donor", email: "donor@example.com",
    }
    donation_id = Donation.insert_all!([attributes]).rows.sole.sole
    donation = Donation.find(donation_id)
    sign_in(user)
    expect do
      approve_dashboard_action("update_donation_donor", donation, name: "Robin Donor", anonymous: true, email: "reviewed@example.com", resend_receipt: true)
    end.to have_enqueued_mail(DonationMailer, :donor_receipt)
    expect(donation.reload.email).to eq("reviewed@example.com")
    expect(donation.name(show_anonymous: true)).to eq("Robin Donor")
    expect(donation).to be_anonymous
    expect(connection.audit_logs.find_by!(action_name: "update_donation_donor").after_state).to include(
      "audit_recipient" => donation.email, "delivery_status" => "queued", "audit_amount_cents" => donation.amount
    )
  end

  it "reviews application edits and archive status changes" do
    application = create(:event_application)
    sign_in(user)
    approve_dashboard_action("update_event_application", application, name: "New public name")
    expect(application.reload.name).to eq("New public name")
    approve_dashboard_action("archive_event_application", application)
    expect(application.reload).to be_archived
    approve_dashboard_action("unarchive_event_application", application)
    expect(application.reload).not_to be_archived
  end

  it "reviews tag metadata and standalone fees without changing organization settings" do
    sign_in(user)
    approve_dashboard_action("create_organization_tag", event, label: "Equipment", color: "blue", emoji: "⚙️")
    tag = event.tags.find_by!(label: "Equipment")
    approve_dashboard_action("update_organization_tag", tag, label: "Tools")
    expect(tag.reload.label).to eq("Tools")
    approve_dashboard_action("delete_organization_tag", tag)
    expect(event.tags).to be_empty

    expect do
      approve_dashboard_action("charge_standalone_fee", event, amount_cents: 725, memo: "Reviewed fee")
    end.to change { event.fees.manual.count }.by(1)
    expect(event.fees.manual.last.amount_cents_as_decimal).to eq(725)
    expect(connection.audit_logs.find_by!(action_name: "charge_standalone_fee").after_state).to include(
      "audit_recipient" => event.name, "audit_amount_cents" => 725
    )
  end

  def approve_dashboard_action(name, record, **parameters)
    batch = request_actions([{ action_name: name, target_type: record&.class&.name, target_id: record&.id, parameters: }], key: name)
    expect(batch.fetch("status")).to eq("pending")
    get admin_mcp_approval_path(batch.fetch("batch_id"))
    expect(response).to have_http_status(:ok)
    review = response.body
    yield Nokogiri::HTML(review) if block_given?
    post approve_admin_mcp_approval_path(batch.fetch("batch_id")), params: { high_risk_confirmation: "1" }
    item = AdminMcp::ApprovalBatch.find(batch.fetch("batch_id")).items.sole
    expect(item.status).to eq("succeeded"), "#{name}: #{item.error_message}"
    expect(item.result).to include("outcome" => "executed")
    expect(review).to include("Local demo adapter") if item.result["provider_mode"] == "demo_adapter"
    if name.in?(%w[retry_reimbursement_payout reverse_reimbursement_payout])
      state = Nokogiri::HTML(review).at_css("section[aria-label='Current action state']").text
      expect(state).to include("Payout status", "failed", "Payout amount cents", "$20.00")
      expect(review).not_to include("Current amount: $0.00")
      expect(review).to include("the nightly worker does not auto-settle this fixture") if name == "retry_reimbursement_payout"
    end
    if name.in?(%w[reject_wise_transfer reject_paypal_transfer])
      path = record.is_a?(WiseTransfer) ? wise_transfer_process_admin_path(record) : paypal_transfer_process_admin_path(record)
      expect(Nokogiri::HTML(review).css("a[href]").map { |link| URI.parse(link["href"]).path }).to include(path)
      expect(review).to include(record.is_a?(WiseTransfer) ? "$25.00" : "$20.00")
    end
    if name == "bulk_verify_workspaces"
      state = Nokogiri::HTML(review).at_css("section[aria-label='Current action state']")
      expect(state.css("dt").map(&:text)).to include("Eligible workspaces awaiting verification")
      expect(state.css("dd").map(&:text)).to include("1")
    end
    if name.in?(%w[cancel_card_grant stop_check_payment])
      get admin_mcp_approval_path(batch.fetch("batch_id"))
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Executed", "Audit record")
    end
    expect(AdminMcp::AuditLog.find(item.result.fetch("audit_log_id"))).to have_attributes(needed_approval: true, approved_by_user: user)
    item.result
  end

  it "requires approval for additional organization, invoice, invitation, and Workspace actions" do
    invite = create(:organizer_position_invite, event:)
    allow(StripeService::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_admin_mcp_test"))
    invoice = create(:invoice, sponsor: create(:sponsor, event:))
    group = Event::Group.create!(name: "Review cohort", user:)
    workspace = GSuite.create!(event:, domain: "revoke.example.org")
    sign_in(user)

    approve_dashboard_action("add_event_to_group", event, event_group_id: group.id)
    expect(group.events).to include(event)
    approve_dashboard_action("remove_event_from_group", event, event_group_id: group.id)
    expect(group.events.reload).not_to include(event)
    approve_dashboard_action("update_event_settings", event, risk_level: "high")
    expect(event.reload.risk_level).to eq("high")
    approve_dashboard_action("freeze_organization", event)
    expect(event.reload).to be_financially_frozen
    expect do
      approve_dashboard_action("resend_invitation", invite) do |review|
        expect(review.at_css("a[href='#{organizer_position_invite_path(invite)}']")).to be_present
      end
    end.to have_enqueued_mail(OrganizerPositionInvitesMailer, :notify)
    expect(AdminMcp::AuditLog.find_by!(action_name: "resend_invitation").after_state).to include("audit_recipient" => invite.user.email)
    approve_dashboard_action("cancel_invitation", invite) do |review|
      expect(review.at_css("a[href='#{organizer_position_invite_path(invite)}']")).to be_present
    end
    expect(invite.reload).to be_cancelled
    approve_dashboard_action("archive_invoice", invoice) do |review|
      expect(review.text).to include("Current amount: #{Money.from_cents(invoice.item_amount).format(with_currency: true)}", "Sponsor: #{invoice.sponsor.name}")
    end
    expect(invoice.reload.archived_at).to be_present
    approve_dashboard_action("unarchive_invoice", invoice) do |review|
      expect(review.text).to include("Current amount: #{Money.from_cents(invoice.item_amount).format(with_currency: true)}", "Sponsor: #{invoice.sponsor.name}")
    end
    expect(invoice.reload.archived_at).to be_nil
    approve_dashboard_action("revoke_workspace", workspace, reason: "Domain no longer managed")
    expect(workspace.reload.revocation).to be_pending
  end

  it "creates a demo invoice and verifies demo workspaces without contacting providers" do
    source = demo_source
    source.plan.mark_inactive!(Event::Plan::Internal.sti_name)
    sponsor_id = Sponsor.insert_all!([{ event_id: source.id, name: "Demo Sponsor", contact_email: "sponsor@example.com", slug: "admin-mcp-demo-sponsor" }]).rows.sole.sole
    workspace = GSuite.create!(event: source, domain: "admin-mcp-demo-verify.example.org", aasm_state: "verifying")
    other_workspace = GSuite.create!(event: create(:event), domain: "unrelated.example.org", aasm_state: "verifying")
    attributes = {
      event_id: source.id, name: "Demo recurring donor", email: "recurring@example.com",
      amount: 500, stripe_status: "active", stripe_subscription_id: "sub_admin_mcp_demo", url_hash: "demo-recurring-link",
    }
    subscription_id = RecurringDonation.insert_all!([attributes]).rows.sole.sole
    subscription = RecurringDonation.find(subscription_id)
    sign_in(user)
    expect(StripeService::Invoice).not_to receive(:create)
    expect(StripeService::Subscription).not_to receive(:cancel)

    invoice = approve_dashboard_action("create_invoice", source, sponsor_id:, amount_cents: 1200, item_description: "Workshop supplies", due_date: Date.tomorrow.iso8601)
    expect(Invoice.find(invoice.fetch("id"))).to have_attributes(item_amount: 1200, status: "open")
    expect(connection.audit_logs.find(invoice.fetch("audit_log_id")).after_state).to include("audit_amount_cents" => 1200, "audit_recipient" => "Demo Sponsor")
    other_sponsor_id = Sponsor.insert_all!([{ event_id: source.id, name: "Regular Sponsor", contact_email: "regular@example.com", slug: "regular-sponsor" }]).rows.sole.sole
    expect(AdminMcp::DemoProvider.for_action?("create_invoice", source, parameters: { "sponsor_id" => other_sponsor_id })).to be(false)
    verification = approve_dashboard_action("bulk_verify_workspaces", nil) do |review|
      expect(review.css("ul[aria-label='Eligible workspaces'] li").map(&:text)).to eq(["##{workspace.id} #{workspace.domain}"])
      expect(review.css("ul[aria-label='Eligible workspaces'] a").sole["href"]).to eq(google_workspace_process_admin_path(workspace.id))
    end
    expect(connection.audit_logs.find(verification.fetch("audit_log_id")).after_state).to include("verified_workspace_ids" => [workspace.id])
    expect(workspace.reload).to be_verified
    expect(other_workspace.reload).to be_verifying
    approve_dashboard_action("cancel_recurring_donation", subscription) do |review|
      expect(review.css("a").map { |link| link["href"] }).to include(recurring_donations_admin_index_path(recurring_donation_id: subscription.id))
      expect(review.text).to include(Money.from_cents(subscription.amount, "USD").format(with_currency: true))
    end
    expect(subscription.reload).to be_canceled
  end

  it "refuses to verify a workspace whose domain changed after the request" do
    workspace = GSuite.create!(event: demo_source, domain: "admin-mcp-demo-verify.example.org", aasm_state: "verifying")
    request = request_actions([{ action_name: "bulk_verify_workspaces" }])
    batch = connection.approval_batches.find(request.fetch("batch_id"))
    expect(batch.items.sole.parameters.fetch("reviewed_facts")).to include("workspace_domains" => [workspace.domain])
    workspace.update_column(:domain, "admin-mcp-demo.example.org")
    sign_in(user)
    post approve_admin_mcp_approval_path(batch)
    expect(batch.items.sole.reload).to have_attributes(status: "failed", error_message: include("reviewed details changed"))
    expect(workspace.reload).to be_verifying
  end

  def demo_source
    create(:event, :with_positive_balance, slug: "admin-mcp-demo-supply-lab")
  end

  it "creates, updates and deletes a synthetic sponsor and refunds a settled synthetic invoice without Stripe" do
    source = demo_source
    sign_in(user)
    expect(StripeService::Customer).not_to receive(:create)
    expect(StripeService::Customer).not_to receive(:retrieve)
    expect(StripeService::Refund).not_to receive(:create)
    fields = { name: "Admin MCP Demo New Sponsor", contact_email: "new-sponsor@example.com", address_line1: "123 Example Avenue",
               address_city: "San Francisco", address_state: "CA", address_postal_code: "94105", address_country: "US"
}
    sponsor = Sponsor.find(approve_dashboard_action("create_sponsor", source, **fields).fetch("id"))
    approve_dashboard_action("update_sponsor", sponsor, name: "Admin MCP Demo Updated Sponsor")
    expect(sponsor.reload.name).to eq("Admin MCP Demo Updated Sponsor")
    approve_dashboard_action("delete_sponsor", sponsor)
    expect(Sponsor.exists?(sponsor.id)).to be(false)

    sponsor_id = Sponsor.insert_all!([{ event_id: source.id, name: "Admin MCP Demo Sponsor", contact_email: "sponsor@example.com",
                                        slug: AdminMcp::DemoProvider::INVOICE_SPONSOR
}]).rows.sole.sole
    invoice_id = Invoice.insert_all!([{
                                       sponsor_id:, creator_id: user.id, item_description: "Workshop invoice", due_date: Date.tomorrow, item_amount: 5000, total: 5000,
      aasm_state: "paid_v2", status: "paid", stripe_charge_id: AdminMcp::DemoProvider::INVOICE_REFUND_CHARGE,
                                     }]).rows.sole.sole
    invoice = Invoice.find(invoice_id)
    CanonicalTransaction.insert_all!([{ hcb_code: invoice.hcb_code, memo: "Workshop settlement", date: Date.current, amount_cents: 5000 }])
    expect(approve_dashboard_action("refund_invoice", invoice, amount_cents: 2000)).to include("provider_mode" => "demo_adapter")
    expect(invoice.reload).to be_refunded_v2
    expect(connection.audit_logs.find_by!(action_name: "refund_invoice").after_state).to include("audit_amount_cents" => 2000, "audit_recipient" => "Admin MCP Demo Sponsor")
  end

  it "activates a seeded signed application without DocuSeal, Airtable, or an activation email" do
    owner = create(:user, email: AdminMcp::DemoProvider::DEMO_OWNER, verified: true)
    application = create(:event_application, user: owner, name: AdminMcp::DemoProvider::ACTIVATION_APPLICATION, aasm_state: "approved",
                                             description: "Synthetic application for local activation.", address_country: "US")
    contract_id = Contract::FiscalSponsorship.insert_all!([{
                                                            contractable_type: "Event::Application", contractable_id: application.id, aasm_state: "signed", include_videos: false,
                                                          }]).rows.sole.sole
    Contract::Party.insert_all!([
                                  { contract_id:, user_id: owner.id, role: "signee", aasm_state: "signed", signed_at: Time.current },
                                  { contract_id:, user_id: user.id, role: "hcb", aasm_state: "signed", signed_at: Time.current },
                                ])
    sign_in(user)
    expect(Faraday).not_to receive(:get)
    expect(ApplicationsTable).not_to receive(:all)

    expect do
      expect(approve_dashboard_action("activate_event_application", application, risk_level: "zero")).to include("provider_mode" => "demo_adapter")
    end.not_to have_enqueued_mail(Event::ApplicationMailer, :activated)
    organization = application.reload.event
    expect(organization.point_of_contact).to eq(user)
    expect(organization.organizer_positions.find_by!(user: owner)).to have_attributes(role: "manager", fiscal_sponsorship_contract_id: contract_id)
  end

  it "replaces event groups, bulk maps and unmaps bookings, and marks audit tasks after approval" do
    old = user.event_groups.create!(name: "Old cohort")
    new_group = user.event_groups.create!(name: "New cohort")
    old.memberships.create!(event:)
    destination = create(:event)
    transactions = create_list(:canonical_transaction, 2, event:)
    audit_task = Admin::LedgerAudit::Task.create!(ledger_item: transactions.first.ledger_item)
    sign_in(user)

    approve_dashboard_action("replace_event_groups", event, event_group_ids: [new_group.id], new_event_group_name: "Another cohort") do |review|
      expect(review.at_css("#action-0").text).to include("Old cohort", "New cohort", "Another cohort")
    end
    expect(Event::GroupMembership.where(event:).map { |membership| membership.group.name }).to contain_exactly("New cohort", "Another cohort")
    approve_dashboard_action("bulk_map_canonical_transactions", destination, transaction_ids: transactions.map(&:id))
    expect(transactions.map { |transaction| transaction.reload.event }).to eq([destination, destination])
    approve_dashboard_action("unmap_canonical_transaction", transactions.first)
    expect(transactions.first.reload.event).to be_nil
    approve_dashboard_action("flag_ledger_audit_task", audit_task)
    expect(audit_task.reload).to have_attributes(status: "flagged", reviewer: user)
    approve_dashboard_action("mark_ledger_audit_reviewed", audit_task)
    expect(audit_task.reload).to have_attributes(status: "reviewed", reviewer: user)
  end

  it "flags a ledger item after approval and rejects a duplicate flag" do
    item = create(:canonical_transaction, event:).ledger_item
    code = item.hcb_code
    sign_in(user)
    approve_dashboard_action("create_ledger_audit_task", item)
    expect(Admin::LedgerAudit::Task.find_by!(ledger_item: item)).to have_attributes(hcb_code: code, status: "flagged", reviewer: user)

    action = { action_name: "create_ledger_audit_task", target_type: "Ledger::Item", target_id: item.id }
    tool("request_actions", actions: [action], idempotency_key: "duplicate-flag", reason: "Duplicate flag")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
  end

  it "edits a Wise USD amount within staff approval limits and links the paid transfer to its settlement" do
    source = create(:event, :with_positive_balance)
    create(:governance_admin_transfer_limit, user:, amount_cents: 100_000)
    wise = WiseTransfer.find(WiseTransfer.insert_all!([{
                                                        event_id: source.id, ledger_id: source.ledger.id, user_id: user.id, recipient_name: "Vendor", recipient_email: "payments@example.com",
                                                        recipient_country: "GB", payment_for: "Supplies", currency: "GBP", amount_cents: 2000, usd_amount_cents: 2500, aasm_state: "sent",
                                                        wise_id: "1", wise_recipient_id: "00000000-0000-0000-0000-000000000001"
                                                      }]).rows.sole.sole)
    pending = wise.create_canonical_pending_transaction!(event: source, amount_cents: -2500, memo: "Wise settlement", date: Date.current)
    entry = create(:canonical_transaction, event: source, amount_cents: -2600)
    sign_in(user)

    approve_dashboard_action("update_wise_transfer", wise, usd_amount_cents: 2600) do |review|
      expect(review.text).to include("$26.00 USD")
    end
    expect(wise.reload.usd_amount_cents).to eq(2600)
    expect(connection.audit_logs.find_by!(action_name: "update_wise_transfer").after_state).to include(
      "audit_amount_cents" => 2600, "audit_currency" => "USD", "audit_recipient" => "Vendor"
    )
    approve_dashboard_action("link_wise_to_canonical_transaction", entry, wise_transfer_id: wise.id)
    expect(wise.reload).to be_deposited
    expect(entry.reload).to have_attributes(transaction_source: wise, canonical_pending_transaction: pending)
  end

  it "rejects empty or out-of-scope bulk mappings before review" do
    transaction = create(:canonical_transaction, event: create(:event))
    connection.update!(scoped_records: { event_ids: [event.id] })
    [[], [transaction.id]].each do |transaction_ids|
      action = { action_name: "bulk_map_canonical_transactions", target_type: "event", target_id: event.id, parameters: { transaction_ids: } }
      tool("request_actions", actions: [action], idempotency_key: "invalid-mapping", reason: "Reconcile")
      expect(response.parsed_body.dig("result", "isError")).to be(true)
    end
    expect(connection.approval_batches).to be_empty
  end

  it "creates and deletes event groups and creates a referral program and link after approval" do
    sign_in(user)
    group = Event::Group.find(approve_dashboard_action("create_event_group", nil, name: "Staff workshop cohort").fetch("id"))
    group.memberships.create!(event:)
    approve_dashboard_action("delete_event_group", group) do |review|
      expect(review.at_css("a[href='#{statement_of_activity_admin_event_group_path(group)}']")).to be_present
    end
    expect(Event::Group.exists?(group.id)).to be(false)
    expect(event.reload).to be_persisted
    program = Referral::Program.find(approve_dashboard_action("create_referral_program", nil, name: "Workshop signups", redirect_to: "https://example.org/workshop").fetch("id"))
    approve_dashboard_action("create_referral_link", program, name: "Workshop link", slug: "workshop-signup") do |review|
      expect(review.at_css("a[href='#{referral_programs_admin_index_path(anchor: ActionView::RecordIdentifier.dom_id(program))}']")).to be_present
    end
    expect(program.links.sole).to have_attributes(name: "Workshop link", slug: "workshop-signup")
  end

  it "edits wire and Wise remarks and assigns ordinary disbursement categories after approval" do
    allow(ColumnService).to receive(:get).with("/institutions/DEUTDEDB").and_return({ "country_code" => "DE" })
    wire = create(:wire, :pending, event:)
    wise = WiseTransfer.find(WiseTransfer.insert_all!([{
                                                        event_id: event.id, ledger_id: event.ledger.id, user_id: user.id, recipient_name: "Vendor", recipient_email: "vendor@example.com",
      currency: "GBP", amount_cents: 2_000, quoted_usd_amount_cents: 2_500, recipient_country: "GB", payment_for: "Supplies", aasm_state: "pending",
                                                      }]).rows.sole.sole)
    disbursement = create(:disbursement, source_event: event, event: create(:event))
    sign_in(user)

    tool("request_actions", actions: [{ action_name: "update_wire", target_type: "Wire", target_id: wire.id, parameters: {} }],
                            idempotency_key: "empty-wire-edit", reason: "Review empty edit")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
    approve_dashboard_action("update_wire", wire, memo: "Corrected wire memo")
    approve_dashboard_action("update_wise_transfer", wise, payment_for: "Corrected Wise purpose")
    approve_dashboard_action("update_disbursement_category", disbursement, source_transaction_category_slug: "rent", destination_transaction_category_slug: "venue")
    expect(wire.reload.memo).to eq("Corrected wire memo")
    expect(wise.reload.payment_for).to eq("Corrected Wise purpose")
    expect(disbursement.reload.source_transaction_category.slug).to eq("rent")
    expect(disbursement.destination_transaction_category.slug).to eq("venue")
  end

  it "records a demo ACH reversal without sending it to Column" do
    ach = create(:ach_transfer, event: demo_source, recipient_email: AdminMcp::DemoProvider::DEMO_RECIPIENT,
               payment_for: AdminMcp::DemoProvider::REVERSAL_ACH)
    ach.update_columns(aasm_state: "deposited", column_id: "acht_adminmcpdemoreversal")
    sign_in(user)
    allow_any_instance_of(AdminMcp::ApprovalsController).to receive(:enforce_sudo_mode).and_return(true)
    expect(ColumnService).not_to receive(:post)

    expect(approve_dashboard_action("reverse_ach_transfer", ach, reason: "duplicated_entry")).to include("provider_mode" => "demo_adapter")
    expect(ach.reload).to be_reversed
    expect(ach).to be_deposited
    tool("request_actions", actions: [{ action_name: "reverse_ach_transfer", target_type: "AchTransfer", target_id: ach.id,
                                       parameters: { reason: "duplicated_entry" }
}], idempotency_key: "already-reversed", reason: "Duplicate")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
  end

  it "resends and voids contracts, activates signed applications, and deletes only demo organizations" do
    allow(User).to receive(:system_user).and_return(user)
    application = create(:event_application, aasm_state: "approved", description: "A local workshop")
    contract = Contract::FiscalSponsorship.create!(contractable: application, include_videos: false)
    party = contract.parties.create!(user: application.user, role: :signee)
    demo = create(:event, demo_mode: true)
    sign_in(user)

    expect do
      approve_dashboard_action("resend_contract", contract, party_id: party.id) do |review|
        expect(review.css("a").map { |link| [link.text, link["href"]] }).to include(
          ["Contract ##{contract.id}", contracts_admin_index_path(contract_id: contract.id)]
        )
      end
    end.to have_enqueued_mail(Contract::PartyMailer, :notify)
    expect(Contract::PartyMailer.with(party:).notify.message.subject).to include(application.name)
    expect(connection.audit_logs.find_by!(action_name: "resend_contract").after_state).to include("delivery_status" => "queued")
    approve_dashboard_action("void_contract", contract)
    expect(contract.reload).to be_voided

    agreement = Contract::FiscalSponsorship.create!(contractable: application, include_videos: false)
    agreement.parties.create!(user: application.user, role: :signee)
    agreement.update_column(:aasm_state, "signed")
    allow_any_instance_of(Contract::Party).to receive(:sync_with_docuseal)
    allow_any_instance_of(Contract::FiscalSponsorship).to receive(:create_document!)
    allow(ApplicationsTable).to receive(:all).and_return([])
    approve_dashboard_action("activate_event_application", application, risk_level: "zero")
    expect(application.reload.event).to have_attributes(description: "A local workshop", point_of_contact: user)

    approve_dashboard_action("delete_demo_organization", demo)
    expect(Event.with_deleted.find(demo.id)).to be_deleted
    tool("request_actions", actions: [{ action_name: "delete_demo_organization", target_type: "Event", target_id: event.id }],
                            idempotency_key: "not-demo", reason: "Review")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
    expect(event.reload).not_to be_deleted
  end

  it "cancels pending transfers and requests reimbursement changes after approval" do
    source = demo_source
    create(:governance_admin_transfer_limit, user:, amount_cents: 100_000)
    ach = create(:ach_transfer, event: source, creator: user)
    disbursement = create(:disbursement, source_event: source, aasm_state: "reviewing")
    report = create(:reimbursement_report, event: source, aasm_state: :submitted)
    attributes = { event_id: source.id, user_id: user.id, recipient_name: "Demo vendor", recipient_email: "payments@example.com", amount_cents: 2000 }
    wise = WiseTransfer.find(WiseTransfer.insert_all!([attributes.merge(ledger_id: source.ledger.id, currency: "GBP",
                                                                        aasm_state: "pending", quoted_usd_amount_cents: 2500, recipient_country: "GB", payment_for: "Admin MCP Demo Wise")]).rows.sole.sole)
    wise.create_canonical_pending_transaction!(event: source, amount_cents: -2500, memo: "Demo Wise", date: Date.current)
    paypal = PaypalTransfer.find(PaypalTransfer.insert_all!([attributes.merge(payment_for: "Admin MCP Demo PayPal", memo: "Synthetic manual payout", aasm_state: "pending")]).rows.sole.sole)
    paypal.create_canonical_pending_transaction!(event: source, amount_cents: -2000, memo: "Demo PayPal", date: Date.current)
    sign_in(user)

    approve_dashboard_action("cancel_ach_transfer", ach)
    expect(ach.reload).to be_rejected
    approve_dashboard_action("cancel_disbursement", disbursement)
    expect(disbursement.reload).to be_rejected
    approve_dashboard_action("approve_wise_transfer", wise)
    expect(wise.reload).to be_approved
    approve_dashboard_action("reject_wise_transfer", wise)
    expect(wise.reload).to be_rejected
    approve_dashboard_action("reject_paypal_transfer", paypal)
    expect(paypal.reload).to be_rejected
    approve_dashboard_action("request_reimbursement_changes", report, content: "Please attach the receipt")
    expect(report.reload).to be_draft
    expect(report.comments.sole).to be_changes_requested
  end

  it "advertises additional dashboard actions and their parameters" do
    post "/admin/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                       headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{credentials.last}" }
    schema = response.parsed_body.fetch("result").fetch("tools").find { |tool| tool["name"] == "request_actions" }.fetch("inputSchema")
    properties = schema.dig("properties", "actions", "items", "properties")
    contracts = {
      approve_organization: "none", reject_organization: "none", fail_wise_transfer: "reason: string", fail_paypal_transfer: "none",
      fulfill_disbursement: "none", cancel_payment: "none", set_running_balance: "running_balance_enabled: boolean",
      set_workspace_immunity: "immune_to_revocation: boolean", cancel_workspace_revocation: "none",
      make_card_design_common: "none", make_card_design_unlisted: "none", assign_canonical_transaction: "event_id: integer or string",
      assign_organizer_removal: "none", unassign_organizer_removal: "none", close_organizer_removal: "none", reopen_organizer_removal: "none",
      unlock_user_cards: "hours: integer (1–720; defaults to 24)",
      set_ach_speed: "same_day: boolean",
    }
    contracts.each do |name, parameter_doc|
      expect(properties.dig("action_name", "enum")).to include(name.to_s)
      expect(properties.dig("parameters", "description")).to include("#{name}: #{parameter_doc}")
      expect(AdminMcp::ActionRegistry.classify(name.to_s)).to eq(:requires_approval)
    end
  end

  it "applies organization decisions, updates Workspace immunity, and cancels a scheduled revocation" do
    event.mark_pending!
    workspace = GSuite.create!(event:, domain: "revocation.example.org")
    workspace.create_revocation!(reason: :other, other_reason: "Review requested")
    sign_in(user)

    approve_dashboard_action("approve_organization", event)
    expect(event.reload).to be_approved
    approve_dashboard_action("reject_organization", event)
    expect(event.reload).to be_rejected
    approve_dashboard_action("cancel_workspace_revocation", workspace)
    expect(workspace.reload.revocation).to be_nil
    workspace.create_revocation!(reason: :other, other_reason: "Another review")
    approve_dashboard_action("set_workspace_immunity", workspace, immune_to_revocation: true)
    expect(workspace.reload).to be_immune_to_revocation
    expect(workspace.revocation).to be_nil
  end

  it "assigns, unassigns, closes, and reopens organizer removal requests without removing the organizer" do
    position = create(:organizer_position, event:)
    request = position.organizer_position_deletion_requests.create!(submitted_by: user, reason: "Review this position")
    sign_in(user)

    approve_dashboard_action("assign_organizer_removal", request) do |review|
      expect(review.css("a").map { |link| link["href"] }).to include(organizer_position_deletion_request_path(request))
    end
    expect(request.reload.assignee).to eq(user)
    approve_dashboard_action("unassign_organizer_removal", request)
    expect(request.reload.assignee).to be_nil
    approve_dashboard_action("close_organizer_removal", request)
    expect(request.reload.closed_by).to eq(user)
    approve_dashboard_action("reopen_organizer_removal", request)
    expect(request.reload).to be_under_review
    expect(position.reload).not_to be_deleted
  end

  it "updates card design visibility, auditor running-balance access, and lock duration" do
    design = StripeCard::PersonalizationDesign.create!(event:, color: :black, stripe_status: "active")
    auditor = create(:user, :make_auditor)
    sign_in(user)

    approve_dashboard_action("make_card_design_common", design)
    expect(design.reload).to have_attributes(common: true, event: nil)
    approve_dashboard_action("make_card_design_unlisted", design) do |review|
      expect(review.css("a").map { |link| link["href"] }).to include(stripe_cards_personalization_design_path(design))
    end
    expect(design.reload).to be_unlisted
    approve_dashboard_action("set_running_balance", auditor, running_balance_enabled: true)
    expect(auditor.reload).to be_running_balance_enabled

    freeze_time do
      approve_dashboard_action("unlock_user_cards", auditor, hours: 48)
      expect(auditor.reload.card_locking_suppressed_until).to eq(48.hours.from_now)
    end
    tool("request_actions", actions: [{ action_name: "unlock_user_cards", target_type: "User", target_id: auditor.id, parameters: { hours: 0 } }],
                            idempotency_key: "invalid-hours", reason: "Review")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
  end

  it "records transfer failures, fulfills a standalone disbursement, cancels a payment, and assigns a canonical transaction" do
    source = demo_source
    attributes = { event_id: source.id, user_id: user.id, recipient_name: "Demo vendor", recipient_email: "payments@example.com", amount_cents: 2000 }
    wise = WiseTransfer.find(WiseTransfer.insert_all!([attributes.merge(ledger_id: source.ledger.id, currency: "GBP",
                                                                        aasm_state: "pending", quoted_usd_amount_cents: 2500, recipient_country: "GB", payment_for: "Admin MCP Demo Wise")]).rows.sole.sole)
    wise.create_canonical_pending_transaction!(event: source, amount_cents: -2500, memo: "Demo Wise", date: Date.current)
    paypal = PaypalTransfer.find(PaypalTransfer.insert_all!([attributes.merge(payment_for: "Admin MCP Demo PayPal", memo: "Synthetic manual payout", aasm_state: "pending")]).rows.sole.sole)
    paypal.create_canonical_pending_transaction!(event: source, amount_cents: -2000, memo: "Demo PayPal", date: Date.current)
    disbursement = create(:disbursement, source_event: source, aasm_state: "pending")
    payment = create(:payment, payee: create(:payee, event: source))
    transaction = source.canonical_transactions.first!
    ach = create(:ach_transfer, event: source, creator: user)
    sign_in(user)

    approve_dashboard_action("set_ach_speed", ach, same_day: true)
    expect(ach.reload).to be_same_day
    approve_dashboard_action("fail_wise_transfer", wise, reason: "Account closed")
    expect(wise.reload).to be_failed
    approve_dashboard_action("fail_paypal_transfer", paypal)
    expect(paypal.reload).to be_failed
    approve_dashboard_action("fulfill_disbursement", disbursement)
    expect(disbursement.reload).to be_in_transit
    approve_dashboard_action("cancel_payment", payment) do |review|
      expect(review.css("a").map { |link| link["href"] }).to include(payment_path(payment))
      expect(review.text).to include("Current amount: #{payment.amount.format(with_currency: true)}", "Payee: #{payment.payee.display_name}")
    end
    expect(payment.reload).to be_canceled
    expect(connection.audit_logs.find_by!(action_name: "cancel_payment").after_state).to include("audit_amount_cents" => payment.amount_cents, "audit_recipient" => payment.payee.display_name)
    approve_dashboard_action("assign_canonical_transaction", transaction, event_id: event.id)
    expect(transaction.reload.canonical_event_mapping.event).to eq(event)
    expect(transaction.ledger_item.primary_ledger).to eq(event.ledger)
  end

  it "advertises each final dashboard action and its approval parameter contract" do
    post "/admin/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                       headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{credentials.last}" }
    schema = response.parsed_body.fetch("result").fetch("tools").find { |tool| tool["name"] == "request_actions" }.fetch("inputSchema")
    properties = schema.dig("properties", "actions", "items", "properties")
    contracts = {
      create_card_grant: "email: string, amount_cents: integer, purpose: string, instructions: string",
      activate_card_grant: "none", cancel_card_grant: "none", top_up_card_grant: "amount_cents: integer",
      withdraw_card_grant: "amount_cents: integer", cancel_card: "none",
      override_phone_verification: "bypassed: boolean", create_check: "amount_cents: integer, memo: string, payment_for: string, payment_recipient_id: integer or string",
      approve_check: "none", stop_check_payment: "none", retry_reimbursement_payout: "none", reverse_reimbursement_payout: "none",
      send_real_time_ach: "none", send_wise_transfer: "amount_cents: integer, wise_id: string, wise_recipient_id: string",
      send_paypal_transfer: "confirmed_manually_sent: boolean", verify_workspace: "none",
      move_reimbursement_expense: "report_id: integer", update_document: "name: string, category: string",
      update_donation_donor: "name: string, anonymous: boolean, email: string, resend_receipt: boolean",
      freeze_organization: "none", delete_demo_organization: "none", update_event_settings: "plan: string, country: string",
      add_event_to_group: "event_group_id: integer", remove_event_from_group: "event_group_id: integer",
      cancel_invitation: "none", resend_invitation: "none", cancel_ach_transfer: "none", approve_wise_transfer: "none",
      reject_wise_transfer: "none", reject_paypal_transfer: "none", cancel_disbursement: "none",
      request_reimbursement_changes: "content: string", archive_invoice: "none", unarchive_invoice: "none",
      void_contract: "none", resend_contract: "party_id: integer", revoke_workspace: "reason: string",
      activate_event_application: "risk_level: string", cancel_recurring_donation: "none",
      update_card_controls: "cash_withdrawal_enabled: boolean", bulk_verify_workspaces: "none", create_invoice: "sponsor_id: integer",
      create_event_group: "name: string", delete_event_group: "none", create_referral_program: "name: string, redirect_to: string",
      create_referral_link: "name: string, slug: string", update_wire: "memo: string, payment_for: string",
      update_wise_transfer: "payment_for: string, usd_amount_cents: integer", update_disbursement_category: "source_transaction_category_slug: string",
      reverse_ach_transfer: "reason: string, description: string",
      create_sponsor: "name: string, contact_email: string", update_sponsor: "name: string, contact_email: string",
      delete_sponsor: "none", refund_invoice: "amount_cents: integer",
    }
    contracts.each do |name, contract|
      expect(properties.dig("action_name", "enum")).to include(name.to_s)
      expect(properties.dig("parameters", "description")).to include("#{name}: #{contract}")
      expect(AdminMcp::ActionRegistry.classify(name.to_s)).to eq(:requires_approval)
    end
  end

  it "creates, funds, activates, and cancels demo grants and cancels a standalone card" do
    source = demo_source
    source.plan.mark_inactive!(Event::Plan::Internal.sti_name)
    owner = create(:user, email: "admin-mcp-demo@example.com")
    cardholder_id = StripeCardholder.insert_all!([{ user_id: owner.id, stripe_id: "ich_admin_mcp_demo" }]).rows.sole.sole
    sign_in(user)
    expect(StripeService::Issuing::Card).not_to receive(:create)
    expect(StripeService::Issuing::Card).not_to receive(:update)
    approve_dashboard_action("override_phone_verification", owner, bypassed: true)
    expect(owner.reload).to be_phone_number_verification_bypassed
    result = approve_dashboard_action("create_card_grant", source, email: owner.email, purpose: "Admin MCP Demo new grant", amount_cents: 1500)
    grant = CardGrant.find(result.fetch("id"))
    expect(grant.amount_cents).to eq(1500)
    expect(connection.audit_logs.find(result.fetch("audit_log_id")).after_state).to include("audit_amount_cents" => 1500, "audit_recipient" => owner.name)
    approve_dashboard_action("top_up_card_grant", grant, amount_cents: 500)
    expect(grant.reload.amount_cents).to eq(2000)
    approve_dashboard_action("withdraw_card_grant", grant, amount_cents: 500)
    expect(grant.reload.amount_cents).to eq(1500)
    expect(approve_dashboard_action("activate_card_grant", grant)).to include("provider_mode" => "demo_adapter")
    expect(grant.reload.stripe_card).to be_active
    expect(approve_dashboard_action("cancel_card_grant", grant)).to include("provider_mode" => "demo_adapter")
    expect(grant.reload).to be_canceled
    expect(grant.stripe_card).to be_canceled

    attributes = {
      event_id: source.id, stripe_cardholder_id: cardholder_id, stripe_id: "ic_admin_mcp_demo_standalone",
      stripe_status: "active", initially_activated: true, card_type: "virtual", stripe_brand: "Visa",
      stripe_exp_month: "12", stripe_exp_year: "2099", last4: "0000",
    }
    card = StripeCard.find(StripeCard.insert_all!([attributes]).rows.sole.sole)
    approve_dashboard_action("update_card_controls", card, cash_withdrawal_enabled: true)
    expect(card.reload).to be_cash_withdrawal_enabled
    expect(approve_dashboard_action("cancel_card", card)).to include("provider_mode" => "demo_adapter")
    expect(card.reload).to be_canceled
  end

  it "creates, issues and stops an outbound demo check and sends a demo realtime ACH" do
    source = demo_source
    create(:governance_admin_transfer_limit, user:, amount_cents: 100_000)
    recipient = source.payment_recipients.create!(name: "Demo vendor", email: "payments@example.com", payment_model: "IncreaseCheck",
                                                  information: { address_line1: "123 Example Street", address_city: "San Francisco", address_state: "CA", address_zip: "94105" })
    ach = create(:ach_transfer, event: source, creator: user, recipient_email: "payments@example.com",
                 payment_for: "Admin MCP Demo realtime ACH", account_number: "000000000", routing_number: "000000000", send_email_notification: false)
    sign_in(user)
    expect(ColumnService).not_to receive(:post)

    check = IncreaseCheck.find(approve_dashboard_action("create_check", source, amount_cents: 1000, memo: "Admin MCP Demo outbound check",
                                                        payment_for: "Workshop supplies", payment_recipient_id: recipient.hashid).fetch("id"))
    expect(check).to be_pending
    expect(connection.audit_logs.find_by!(action_name: "create_check").after_state).to include("audit_amount_cents" => 1000, "audit_recipient" => recipient.name)
    get admin_mcp_settings_path
    expect(response.body).to include("$10.00 USD · #{recipient.name}")
    expect(approve_dashboard_action("approve_check", check)).to include("provider_mode" => "demo_adapter")
    expect(check.reload).to be_column_issued
    expect(approve_dashboard_action("stop_check_payment", check)).to include("provider_mode" => "demo_adapter")
    expect(check.reload).to be_column_stopped
    expect(check.canonical_pending_transaction).to be_declined
    expect(approve_dashboard_action("send_real_time_ach", ach)).to include("provider_mode" => "demo_adapter")
    expect(ach.reload).to be_in_transit
    expect(ach).to be_realtime
  end

  it "retries and reverses failed payout holdings and verifies a demo Workspace" do
    source = demo_source
    owner = create(:user, email: "admin-mcp-demo@example.com")
    create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    retry_report = create(:reimbursement_report, event: source, user: owner, name: "Admin MCP Demo payout retry", aasm_state: :reimbursed)
    retry_report.update_columns(legal_entity_payout_method_id: create(:legal_entity_payout_method).id)
    reverse_report = create(:reimbursement_report, event: source, user: owner, name: "Admin MCP Demo payout reversal", aasm_state: :reimbursed)
    holdings = [retry_report, reverse_report].map { |report| Reimbursement::PayoutHolding.create!(report:, amount_cents: 2000, aasm_state: :failed) }
    workspace = GSuite.create!(event: source, domain: "admin-mcp-demo.example.org", aasm_state: "configuring")
    sign_in(user)
    expect(ColumnService).not_to receive(:post)
    expect(GSuiteService::Verify).not_to receive(:new)

    expect(approve_dashboard_action("retry_reimbursement_payout", retry_report)).to include("provider_mode" => "demo_adapter")
    expect(holdings.first.reload).to be_retry_queued
    Reimbursement::PayoutHoldingService::Nightly.new.run
    expect(holdings.first.reload).to be_retry_queued
    expect(approve_dashboard_action("reverse_reimbursement_payout", reverse_report)).to include("provider_mode" => "demo_adapter")
    expect(reverse_report.reload).to be_reversed
    expect(holdings.last.reload).to be_reversed
    expect(approve_dashboard_action("verify_workspace", workspace)).to include("provider_mode" => "demo_adapter")
    expect(workspace.reload).to be_verified
  end

  it "records demo Wise and PayPal sends without contacting a provider" do
    source = demo_source
    create(:governance_admin_transfer_limit, user:, amount_cents: 100_000)
    attributes = { event_id: source.id, user_id: user.id, recipient_name: "Demo vendor", recipient_email: "payments@example.com", amount_cents: 2000 }
    wise = WiseTransfer.find(WiseTransfer.insert_all!([attributes.merge(ledger_id: source.ledger.id, currency: "GBP",
                                                                        aasm_state: "approved", quoted_usd_amount_cents: 2500, recipient_country: "GB", payment_for: "Admin MCP Demo Wise")]).rows.sole.sole)
    wise.create_canonical_pending_transaction!(event: source, amount_cents: -2500, memo: "Demo Wise", date: Date.current)
    paypal_attributes = attributes.merge(payment_for: "Admin MCP Demo PayPal", memo: "Synthetic manual payout", aasm_state: "pending")
    paypal = PaypalTransfer.find(PaypalTransfer.insert_all!([paypal_attributes]).rows.sole.sole)
    sign_in(user)
    expect(approve_dashboard_action("send_wise_transfer", wise, amount_cents: 2550, wise_id: "1",
                                    wise_recipient_id: "00000000-0000-0000-0000-000000000001")).to include("provider_mode" => "demo_adapter")
    expect(wise.reload).to be_sent
    expect(wise.canonical_pending_transaction.reload.amount_cents).to eq(-2550)
    expect(approve_dashboard_action("send_paypal_transfer", paypal, confirmed_manually_sent: true)).to include("provider_mode" => "demo_adapter")
    expect(paypal.reload).to be_approved
    expect(connection.audit_logs.find_by!(action_name: "send_wise_transfer").after_state).to include(
      "audit_amount_cents" => 2550, "audit_recipient" => "Demo vendor", "audit_currency" => "USD"
    )
    expect(connection.audit_logs.find_by!(action_name: "send_paypal_transfer").after_state).to include(
      "audit_amount_cents" => 2000, "audit_recipient" => "Demo vendor"
    )
    get admin_mcp_settings_path
    expect(Nokogiri::HTML(response.body).text).to include("$25.50 USD", "Demo vendor")
  end

  it "does not record a non-demo PayPal payment without confirmation" do
    attributes = {
      event_id: event.id, user_id: user.id, recipient_name: "Test vendor", recipient_email: "vendor@example.com",
      amount_cents: 2000, payment_for: "Workshop", memo: "Workshop", aasm_state: "pending",
    }
    paypal = PaypalTransfer.find(PaypalTransfer.insert_all!([attributes]).rows.sole.sole)
    sign_in(user)
    action = { action_name: "send_paypal_transfer", target_type: "PaypalTransfer", target_id: paypal.id, parameters: { confirmed_manually_sent: false } }
    tool("request_actions", actions: [action], idempotency_key: "paypal", reason: "Review")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
    expect(paypal.reload).to be_pending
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

  it "refuses conflicting action payloads for an existing idempotency key" do
    result = request_actions([comment_action])
    expect(request_actions([comment_action])).to eq(result)

    tool("request_actions", actions: [comment_action("Different content")], idempotency_key: "review", reason: "Reconcile the ledger")
    error = response.parsed_body.fetch("result")
    expect(error).to include("isError" => true)
    expect(JSON.parse(error.fetch("content").sole.fetch("text"))).to include("error" => "idempotency_conflict")
    expect(event.comments.sole.content).to eq("Verified against the ledger")
  end

  it "rejects an approval without an authenticity token before executing it" do
    original = AdminMcp::ApprovalsController.allow_forgery_protection
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    result = request_actions([comment_action])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(user)
    AdminMcp::ApprovalsController.allow_forgery_protection = true

    expect do
      post approve_admin_mcp_approval_path(batch)
    end.not_to(change { event.comments.count })
    expect(response).to have_http_status(:unprocessable_content)
    expect(batch.reload).to be_pending
  ensure
    AdminMcp::ApprovalsController.allow_forgery_protection = original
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
                                  "destination_event_name" => destination.name, "audit_amount_cents" => 500,
                                  "audit_recipient" => destination.name, "audit_currency" => "USD")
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
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body).at_css("#action-0")
    expect(page.at_css("a[href$='#{contracts_admin_index_path(contract_id: id)}']").text).to eq("Contract ##{id}")
    expect(page.text).to include("Pending")
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(contract.comments.reload.sole).to have_attributes(content: "Staff contract note", admin_only: true)
    expect(run_tool("get_record", record_type: "contract", id:).fetch("comments").sole).to include("added_by_mcp" => true)
  end

  it "shows the member and current role on an organization removal approval" do
    position = create(:organizer_position, event:, role: :member)
    result = request_actions([{ action_name: "remove_user_from_organization", target_type: "OrganizerPosition", target_id: position.id }])
    sign_in(user)
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body).at_css("#action-0")
    expect(page.at_css("a[href='#{event_team_path(event, anchor: ActionView::RecordIdentifier.dom_id(position))}']").text).to eq(position.user.name)
    expect(page.text).to include("Member", "Balance:")
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id")).items.sole).to be_succeeded
    expect(OrganizerPosition.with_deleted.find(position.id)).to be_deleted
  end

  it "shows the effect of freezing and unfreezing a grant's issued card" do
    grant = create(:card_grant, event:, sent_by: user)
    card = create(:stripe_card, event:, card_grant: grant, stripe_status: "active")
    grant.update!(stripe_card: card)
    sign_in(user)
    {
      "freeze_card_grant"   => "Freezes the grant's issued Stripe card so it cannot authorize new charges.",
      "unfreeze_card_grant" => "Restores the grant's issued Stripe card so it can authorize charges again",
    }.each do |action_name, effect|
      result = request_actions([{ action_name:, target_type: "card_grant", target_id: grant.id }], key: action_name)
      get admin_mcp_approval_path(result.fetch("batch_id"))
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("#action-0").text).to include(effect)
    end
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
      after_state: include("status" => "void_v2", "manually_marked_as_paid_at" => nil, "audit_recipient" => unpaid.sponsor.name)
    )
    expect(connection.audit_logs.find_by!(action_name: "mark_invoice_paid")).to have_attributes(
      before_state: { "status" => "open_v2", "manually_marked_as_paid_at" => nil },
      after_state: include("status" => "void_v2", "manually_marked_as_paid_at" => paid_outside_stripe.manually_marked_as_paid_at.iso8601,
                           "audit_recipient" => paid_outside_stripe.sponsor.name)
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
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    workspace_card = page.at_css("#action-0")
    expect(workspace_card.at_css("a[href='#{g_suite_path(workspace)}']").text).to eq(workspace.domain)
    expect(workspace_card.text).to include("Creating", organization.name, "Balance:")
    deposit_card = page.at_css("#action-1")
    expect(deposit_card.at_css("a[href='#{admin_check_deposit_path(deposit_id)}']").text).to eq("Check deposit")
    expect(deposit_card.text).to include("Manual submission required", organization.name, "$50.00 USD")
    expect(GSuite::SetVerificationKeyJob).not_to receive(:perform_later)
    expect(ColumnService).not_to receive(:get)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(CheckDeposit.find(deposit_id)).to be_manual_submission_required
    expect(connection.audit_logs.pluck(:after_state).pluck("outcome")).to eq(%w[deferred_external_provider deferred_external_provider])
  end

  it "rejects an unsent wire and a check awaiting manual submission using the dashboard transitions" do
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
    wire = create(:wire, :pending, event:)
    deposit_attributes = { event_id: event.id, created_by_id: user.id, amount_cents: 5000, increase_status: "manual_submission_required" }
    deposit_id = CheckDeposit.insert_all!([deposit_attributes]).rows.sole.sole
    deposit = CheckDeposit.find(deposit_id)
    deposit.create_canonical_pending_transaction!(event:, amount_cents: deposit.amount_cents, memo: "CHECK DEPOSIT", date: deposit.created_at)
    result = request_actions([
                               { action_name: "reject_wire", target_type: "Wire", target_id: wire.id },
                               { action_name: "reject_check_deposit", target_type: "CheckDeposit", target_id: deposit.id, parameters: { reason: "duplicate" } },
                             ])
    expect(result.fetch("status")).to eq("pending")
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(wire.reload).to be_rejected
    expect(wire.canonical_pending_transaction).to be_declined
    expect(deposit.reload).to be_rejected
    expect(deposit.rejection_reason).to eq("duplicate")
    expect(deposit.canonical_pending_transaction).to be_declined
    expect(connection.audit_logs.order(:id).pluck(:after_state)).to match(
      [include("status" => "rejected", "audit_recipient" => wire.recipient_name),
       include("status" => "rejected", "rejection_reason" => "duplicate", "audit_recipient" => event.name)]
    )
  end

  it "runs provider transitions on synthetic demo records and labels the audit and result" do
    source = create(:event, :with_positive_balance, slug: "admin-mcp-demo-supply-lab")
    owner = create(:user, email: "admin-mcp-demo@example.com")
    cardholder_id = StripeCardholder.insert_all!([{ user_id: owner.id, stripe_id: "ich_admin_mcp_demo" }]).rows.sole.sole
    grant = create(:card_grant, event: source, sent_by: user)
    card_attributes = {
      event_id: source.id, stripe_cardholder_id: cardholder_id, stripe_status: "active", initially_activated: true,
      card_type: "virtual", stripe_brand: "Visa", stripe_exp_month: "12", stripe_exp_year: "2099", last4: "0000",
    }
    cards = %w[grant standalone].map do |kind|
      StripeCard.find(StripeCard.insert_all!([card_attributes.merge(stripe_id: "ic_admin_mcp_demo_#{kind}")]).rows.sole.sole)
    end
    grant.update!(stripe_card: cards.first)
    wire = build(:wire, event: source, ledger: source.ledger, memo: "Admin MCP Demo international equipment vendor",
                 recipient_email: "wire@example.com", account_number: "000000000", bic_code: "DEMOCA00")
    wire.save!(validate: false)
    create(:governance_admin_transfer_limit, user:, amount_cents: 100_000)
    donation_attributes = {
      event_id: source.id, aasm_state: "deposited", amount: 12_500, amount_received: 12_500,
      stripe_payment_intent_id: "pi_admin_mcp_demo", name: "Example Donor", email: "donor@example.com",
    }
    donation_id = Donation.insert_all!([donation_attributes]).rows.sole.sole
    donation = Donation.find(donation_id)
    transaction = create(:canonical_transaction, event: source)
    transaction.update_columns(hcb_code: donation.hcb_code)
    workspace = GSuite.create!(event: source, domain: "admin-mcp-demo.example.org")
    deposit_attributes = { event_id: source.id, created_by_id: owner.id, amount_cents: 5425, increase_status: "manual_submission_required" }
    deposit_id = CheckDeposit.insert_all!([deposit_attributes]).rows.sole.sole
    deposit = CheckDeposit.find(deposit_id)
    sign_in(user)
    expect(StripeService::Issuing::Card).not_to receive(:update)
    expect(StripeService::Refund).not_to receive(:create)
    expect(ColumnService).not_to receive(:post)
    expect(ColumnService).not_to receive(:get)
    expect(GSuite::SetVerificationKeyJob).not_to receive(:perform_later)

    actions = [
      ["freeze_card_grant", grant, {}, cards.first, :frozen?],
      ["unfreeze_card_grant", grant, {}, cards.first, :active?],
      ["lock_card", cards.last, {}, cards.last, :frozen?],
      ["unlock_card", cards.last, {}, cards.last, :active?],
      ["send_wire", wire, {}, wire, :approved?],
      ["refund_donation", donation, { amount_cents: 12_500 }, donation, :refunded?],
      ["approve_workspace", workspace, {}, workspace, :configuring?],
      ["submit_check_deposit", deposit, { column_id: "chk_example" }, deposit, :submitted?],
    ]
    actions.each do |action_name, target, parameters, changed_record, predicate|
      batch = request_actions([{ action_name:, target_type: target.class.name, target_id: target.id, parameters: }], key: action_name)
      expect(batch.fetch("status")).to eq("pending")
      expect(changed_record.reload.public_send(predicate)).to be(false)
      post approve_admin_mcp_approval_path(batch.fetch("batch_id"))
      item = connection.approval_batches.find(batch.fetch("batch_id")).items.sole
      if action_name.in?(%w[send_wire submit_check_deposit])
        expect(item.parameters.fetch("reviewed_facts")).to include("provider_mode" => "demo_adapter")
      end
      expect(item.status).to eq("succeeded"), "#{action_name}: #{item.error_message}"
      expect(item.result).to include("outcome" => "executed", "provider_mode" => "demo_adapter", "provider_sync" => "skipped_placeholder_credentials")
      expect(connection.audit_logs.find_by!(approval_item: item).after_state).to include("provider_mode" => "demo_adapter")
      if action_name == "send_wire"
        expect(connection.audit_logs.find_by!(approval_item: item).after_state).to include(
          "audit_amount_cents" => item.parameters.fetch("reviewed_facts").fetch("amount_cents"), "audit_recipient" => wire.recipient_name
        )
      elsif action_name == "submit_check_deposit"
        expect(connection.audit_logs.find_by!(approval_item: item).after_state).to include(
          "audit_amount_cents" => deposit.amount_cents, "audit_recipient" => source.name
        )
      end
      expect(changed_record.reload.public_send(predicate)).to be(true)
    end
    expect(transaction.fee.reload.reason).to eq("donation_refunded")
    expect(deposit.reload.column_id).to eq("chk_example")
  end

  it "changes account lock and Workspace settings only after approval" do
    target = create(:user)
    workspace = GSuite.create!(event:, domain: "workshops.example.org", max_accounts: 75)
    sign_in(user)
    invalid = { action_name: "edit_workspace", target_type: "GSuite", target_id: workspace.id, parameters: { max_accounts: 0 } }
    tool("request_actions", actions: [invalid], idempotency_key: "invalid-limit", reason: "Review")
    expect(response.parsed_body.dig("result", "isError")).to be(true)
    [
      ["lock_user_account", target, {}, -> { target.reload.locked? }, false, true],
      ["unlock_user_account", target, {}, -> { target.reload.locked? }, true, false],
      ["edit_workspace", workspace, { max_accounts: 100 }, -> { workspace.reload.max_accounts }, 75, 100],
    ].each do |action_name, record, parameters, state, before, after|
      batch = request_actions([{ action_name:, target_type: record.class.name, target_id: record.id, parameters: }], key: action_name)
      expect(batch.fetch("status")).to eq("pending")
      expect(state.call).to eq(before)
      post approve_admin_mcp_approval_path(batch.fetch("batch_id"))
      expect(state.call).to eq(after)
    end
  end

  it "waives and reinstates an existing HCB revenue fee through approval" do
    transaction = create(:canonical_transaction, event:, amount_cents: 100_000)
    fee = transaction.fee
    fee.update!(reason: :revenue, amount_cents_as_decimal: 7000)
    sign_in(user)
    %w[waive_fee reinstate_fee].each do |action_name|
      result = request_actions([{ action_name:, target_type: "canonical_transaction", target_id: transaction.id }], key: action_name)
      expect(result.fetch("status")).to eq("pending")
      post approve_admin_mcp_approval_path(result.fetch("batch_id")), params: { high_risk_confirmation: "1" }
      item = connection.approval_batches.find(result.fetch("batch_id")).items.sole
      expect(item.status).to eq("succeeded"), item.error_message
      expect(fee.reload.reason).to eq(action_name == "waive_fee" ? "revenue_waived" : "revenue")
    end
    expect(fee.amount_cents_as_decimal).to eq(BigDecimal("100000") * BigDecimal(event.revenue_fee.to_s))
    expect(connection.audit_logs.find_by!(action_name: "waive_fee").after_state).to include("fee_cents" => "0.0", "fee_reason" => "revenue_waived")
    get admin_mcp_settings_path
    expect(Nokogiri::HTML(response.body).text).to include("$1,000.00", "Fee reason: revenue → revenue_waived")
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
    expect(connection.audit_logs.sole).to have_attributes(
      before_state: { "status" => "pending" },
      after_state: { "status" => "scheduled", "audit_amount_cents" => ach.amount, "audit_recipient" => ach.recipient_name, "audit_currency" => "USD" }
    )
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
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response.body).to include("Provider unavailable", "Execution effect", wire.recipient_email)
    expect_any_instance_of(Wire).not_to receive(:send_wire!)
    post approve_admin_mcp_approval_path(result.fetch("batch_id")), params: { high_risk_confirmation: "1" }
    item = connection.approval_batches.find(result.fetch("batch_id")).items.sole
    expect(item.result).to include("outcome" => "deferred_external_provider")
    expect(item).to be_deferred
    status = run_tool("get_request_status", batch_id: result.fetch("batch_id"))
    expect(status.fetch("items").sole).to include("status" => "deferred")
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response.body).to include("Status: Deferred")
    expect(wire.reload).to be_pending
  end

  it "allows an organization manager to approve pending check and wire rejections, but not an outsider" do
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
    manager = create(:user)
    create(:organizer_position, event:, user: manager, role: :manager)
    check = IncreaseCheck.create!(event:, user:, memo: "Workshop check", payment_for: "Workshop", amount: 4500,
                                  recipient_name: "Supplier", recipient_email: "supplier@example.com",
                                  address_line1: "123 Main St", address_city: "San Francisco", address_state: "CA", address_zip: "94105")
    wire = create(:wire, :pending, event:)
    result = request_actions([
                               { action_name: "cancel_check", target_type: "increase_check", target_id: check.id },
                               { action_name: "reject_wire", target_type: "wire", target_id: wire.id },
                             ])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(create(:user))
    post approve_admin_mcp_approval_path(batch), params: { high_risk_confirmation: "1" }
    expect(batch.reload).to be_pending

    sign_in(manager)
    post approve_admin_mcp_approval_path(batch), params: { high_risk_confirmation: "1" }
    expect(batch.reload).to be_approved
    expect(check.reload).to be_rejected
    expect(wire.reload).to be_rejected
  end

  it "requires high-risk confirmation for high-value fulfillment and canonical mappings" do
    transfer = create(:disbursement, source_event: event, aasm_state: "pending", amount: 250_000)
    transaction = create(:canonical_transaction, event:, amount_cents: -100_000)
    smaller = create_list(:canonical_transaction, 2, event:, amount_cents: -50_000)
    actions = [
      { action_name: "fulfill_disbursement", target_type: "disbursement", target_id: transfer.id },
      { action_name: "assign_canonical_transaction", target_type: "canonical_transaction", target_id: transaction.id, parameters: { event_id: event.id } },
      { action_name: "bulk_map_canonical_transactions", target_type: "event", target_id: event.id, parameters: { transaction_ids: smaller.map(&:id) } },
    ]
    result = request_actions(actions)
    expect(result.fetch("items").pluck("risk_level")).to eq(%w[high high high])
    sign_in(user)
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(Nokogiri::HTML(response.body).at_css("input[name='high_risk_confirmation']")).to be_present
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response).to have_http_status(:unprocessable_content)
    expect(transfer.reload).to be_pending
  end

  it "refuses to send when the reviewed Column provider mode changed" do
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
    wire = create(:wire, :pending, event:)
    result = request_actions([{ action_name: "send_wire", target_type: "wire", target_id: wire.id }])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    expect(batch.items.sole.parameters.fetch("reviewed_facts")).to include("provider_mode" => "unavailable")
    allow(AdminMcp::ActionRegistry).to receive(:column_provider_mode).and_return("live")
    expect_any_instance_of(Wire).not_to receive(:send_wire!)
    sign_in(user)
    post approve_admin_mcp_approval_path(batch)
    expect(batch.items.sole.reload).to have_attributes(status: "failed", error_message: include("reviewed details changed"))
    expect(wire.reload).to be_pending
  end

  it "requires a signed-in superadmin to approve a transfer limit increase without altering account access" do
    user.update!(access_level: :superadmin)
    target = create(:user, :make_admin)
    result = request_actions([{ action_name: "update_transfer_limit", target_type: "user", target_id: target.id, parameters: { amount_cents: 500_000 } }])
    expect(result).to include("status" => "pending", "risk_level" => "high")
    sign_in(create(:user, :make_admin))
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_pending
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id")), params: { high_risk_confirmation: "1" }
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
    status = run_tool("get_request_status", batch_id: batch.id)
    expect(status).to include("rejection_reason" => "Not needed", "decided_at" => be_present, "_untrusted_content_fields" => ["rejection_reason"])
    expect(status.fetch("items").sole).to include("_untrusted_content_fields" => ["summary"])
    get admin_mcp_approval_path(batch)
    expect(response.body).to include("Rejection reason (untrusted): Not needed")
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
    expect(run_tool("get_sensitive_data", batch_id: result.fetch("batch_id"))).to include(
      "fields" => { "birthday" => "2000-02-01" }, "_untrusted_content_fields" => ["birthday"]
    )
    expect(connection.audit_logs.exists?(action_name: "get_sensitive_data")).to be(true)
  end

  it "keeps sensitive sharing pending when another administrator or member attempts to decide it" do
    member = create(:user)
    create(:organizer_position, event:, user: member)
    batch_id = run_tool("request_sensitive_data_access", record_type: "user", id: member.id, fields: ["email"],
                                                       reason: "Check the profile", idempotency_key: "owner-only").fetch("batch_id")
    batch = connection.approval_batches.find(batch_id)

    [create(:user, :make_admin), member].each do |reviewer|
      sign_in(reviewer)
      get admin_mcp_approval_path(batch)
      expect(response).to redirect_to(root_path)
      post approve_admin_mcp_approval_path(batch)
      expect(response).to redirect_to(root_path)
      post reject_admin_mcp_approval_path(batch)
      expect(response).to redirect_to(root_path)
      expect(batch.reload).to be_pending
    end
    tool("get_sensitive_data", batch_id:)
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
    expect(connection.audit_logs.where(action_name: %w[approve_sensitive_data_access get_sensitive_data])).to be_empty
  end

  it "hides staff-only sensitive batch metadata on the same connection in user-level pretend mode" do
    unrelated_user = create(:user, birthday: Date.new(2000, 2, 1))
    batch_id = run_tool("request_sensitive_data_access", record_type: "user", id: unrelated_user.id, fields: ["birthday"],
                                                       reason: "Verify profile", idempotency_key: "pretend-status").fetch("batch_id")
    expect(run_tool("get_request_status", batch_id:).fetch("items").sole).to include("target_id" => unrelated_user.id)

    user.update!(pretend_is_not_admin: true)
    tool("get_request_status", batch_id:)
    result = response.parsed_body.fetch("result")
    expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "not_found")
    expect(result).not_to have_key("structuredContent")
  end

  it "hides an entire saved batch when any target falls outside the current scope or memberships" do
    visible, private_event = create_list(:event, 2, is_public: false)
    membership = create(:organizer_position, user:, event: private_event, role: :manager)
    create(:organizer_position, user:, event: visible, role: :manager)
    actions = [visible, private_event].map do |target|
      { action_name: "update_event_name", target_type: "event", target_id: target.id, parameters: { name: "Reviewed" } }
    end
    batch_id = request_actions(actions).fetch("batch_id")
    lookups = [{ batch_id: }, { idempotency_key: "review" }]
    assert_hidden = -> do
      lookups.each do |lookup|
        tool("get_request_status", **lookup)
        result = response.parsed_body.fetch("result")
        expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "not_found")
        expect(result).not_to have_key("structuredContent")
      end
    end

    connection.update!(scoped_records: { event_ids: [visible.id] })
    assert_hidden.call
    connection.update!(scoped_records: {})
    user.update!(access_level: :user)
    expect(run_tool("get_request_status", batch_id:).fetch("items").pluck("target_id")).to eq([visible.id, private_event.id])
    membership.destroy!
    assert_hidden.call
  end

  it "does not disclose a private disbursement destination after staff demotion" do
    source = create(:event, :with_positive_balance, is_public: false)
    destination = create(:event, is_public: false)
    create(:organizer_position, user:, event: source, role: :manager)
    action = {
      action_name: "create_disbursement", target_type: "event", target_id: source.id,
      parameters: { destination_event_id: destination.id, amount_cents: 100, name: "Reviewed" },
    }
    batch_id = request_actions([action]).fetch("batch_id")
    expect(run_tool("get_request_status", batch_id:).fetch("items").sole.fetch("summary")).to include(destination.name)
    user.update!(access_level: :user)
    tool("get_request_status", batch_id:)
    result = response.parsed_body.fetch("result")
    expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "not_found")
    expect(result).not_to have_key("structuredContent")
  end

  it "preserves the requester's status after approval deletes a private target, but not after access is narrowed" do
    organization = create(:event, is_public: false)
    membership = create(:organizer_position, event: organization, user:, role: :manager)
    connection.update!(action_permissions: { "delete_internal_comment" => "require_approval" })
    comment = create(:comment, commentable: organization, user:, admin_only: true)
    action = { action_name: "delete_internal_comment", target_type: "Comment", target_id: comment.id }
    batch_id = request_actions([action]).fetch("batch_id")
    sign_in(user)
    post approve_admin_mcp_approval_path(batch_id)
    expect(Comment.exists?(comment.id)).to be(false)
    expect(run_tool("get_request_status", batch_id:)).to include("status" => "approved")
    expect(run_tool("get_request_status", idempotency_key: "review").fetch("items").sole).to include("status" => "succeeded")

    assert_hidden = -> do
      tool("get_request_status", batch_id:)
      result = response.parsed_body.fetch("result")
      expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "not_found")
      expect(result).not_to have_key("structuredContent")
    end
    connection.update!(scoped_records: { event_ids: [] })
    assert_hidden.call
    connection.update!(scoped_records: {}, pretend_is_not_admin: true)
    assert_hidden.call
    connection.update!(pretend_is_not_admin: false)
    user.update!(access_level: :user)
    assert_hidden.call
    user.update!(access_level: :admin)
    membership.destroy!
    assert_hidden.call
  end

  it "hides status when a pending request loses its target independently of execution" do
    organization = create(:event, is_public: false)
    connection.update!(action_permissions: { "delete_internal_comment" => "require_approval" })
    comment = create(:comment, commentable: organization, user:, admin_only: true)
    action = { action_name: "delete_internal_comment", target_type: "Comment", target_id: comment.id }
    batch_id = request_actions([action]).fetch("batch_id")
    expect(run_tool("get_request_status", batch_id:)).to include("status" => "pending")
    comment.destroy!

    tool("get_request_status", batch_id:)
    result = response.parsed_body.fetch("result")
    expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "not_found")
    expect(result).not_to have_key("structuredContent")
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
    [{ scoped_records: { event_ids: [event.id] } }, { pretend_is_not_admin: true }].each do |settings|
      _, restricted_token = AdminMcp::Connection.generate_for(user:, name: "Restricted agent", **settings)
      tool("get_request_status", batch_id: batch.id, token: restricted_token)
      result = response.parsed_body.fetch("result")
      expect(result).to include("isError" => true)
      expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "not_found")
    end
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
    form = Nokogiri::HTML(response.body)
    expect(form.at_css('select[name="connection[permissions][add_tag]"]')).to be_present
    expect(form.at_css('input[name="connection[scopes][event_ids]"]')).to be_present
    patch admin_mcp_connection_path(new_connection), params: { connection: { permissions: { add_tag: "require_approval", remove_tag: "" }, scopes: { event_ids: "3, 7", contract_ids: "none" } } }
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(new_connection.reload).to have_attributes(action_permissions: { "add_tag" => "require_approval" }, scoped_records: { "event_ids" => [3, 7], "contract_ids" => [] })
    patch admin_mcp_connection_path(new_connection), params: { connection: { scopes: { event_ids: "3, invalid" } } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(new_connection.reload.scoped_records).to include("event_ids" => [3, 7])
    patch admin_mcp_connection_path(new_connection), params: { connection: { pretend_is_not_admin: "1", action_permissions: '{"add_tag":"block"}', scoped_records: '{"event_ids":[1]}' } }
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(new_connection.reload).to have_attributes(pretend_is_not_admin: true, action_permissions: { "add_tag" => "block" }, scoped_records: { "event_ids" => [1] })
    patch admin_mcp_connection_path(new_connection), params: { connection: { action_permissions: '{"add_internal_comments":"block"}' } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(new_connection.reload.action_permissions).to eq("add_tag" => "block")
    ['{"unknown_ids":[1]}', '{"event_ids":["1"]}'].each do |scope|
      patch admin_mcp_connection_path(new_connection), params: { connection: { scoped_records: scope } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(new_connection.reload.scoped_records).to eq("event_ids" => [1])
    end
  end

  it "reviews the dashboard organization settings before changing the contact or fee waiver eligibility" do
    event.update!(point_of_contact: create(:user, :make_admin), fee_waiver_eligible: false)
    sign_in(user)
    approve_dashboard_action("claim_point_of_contact", event) do |review|
      expect(review.text).to include("Point of contact")
    end
    expect(event.reload.point_of_contact).to eq(user)

    approve_dashboard_action("toggle_fee_waiver_eligibility", event) do |review|
      expect(review.text).to include("Fee waiver eligible", "false")
    end
    expect(event.reload).to be_fee_waiver_eligible
  end

  it "requires high-risk confirmation for a valid manual bank transaction" do
    raw = create(:raw_csv_transaction, unique_bank_identifier: "Test ledger")
    create(:hashed_transaction, raw_csv_transaction: raw, unique_bank_identifier: "Test ledger")
    parameters = { unique_bank_identifier: "Test ledger", date: "2026-01-02", amount_cents: -2500, memo: "Manual adjustment" }
    actions = [{ action_name: "create_raw_transaction", parameters: }]
    batch = request_actions(actions, key: "manual-bank-entry")
    sign_in(user)
    get admin_mcp_approval_path(batch.fetch("batch_id"))
    expect(response.body).to include("Manual transaction for Test ledger on 2026-01-02", "High risk")
    expect(Nokogiri::HTML(response.body).at_css("a[href='#{raw_transactions_admin_index_path(unique_bank_identifier: 'Test ledger')}']")).to be_present
    expect do
      post approve_admin_mcp_approval_path(batch.fetch("batch_id"))
    end.not_to change(RawCsvTransaction, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect do
      post approve_admin_mcp_approval_path(batch.fetch("batch_id")), params: { high_risk_confirmation: "1" }
    end.to change(RawCsvTransaction, :count).by(1)
    expect(RawCsvTransaction.last).to have_attributes(unique_bank_identifier: "Test ledger", date_posted: Date.new(2026, 1, 2), amount_cents: -2500)
  end

  it "reviews the specific contract and sends a replacement after approval" do
    allow(User).to receive(:system_user).and_return(user)
    application = create(:event_application, aasm_state: "approved", description: "A contract to replace")
    contract = Contract::FiscalSponsorship.create!(contractable: application, include_videos: false)
    contract.parties.create!(user: application.user, role: :signee)
    allow(AdminMcp::ActionRegistry).to receive(:provider_available?).with(Credentials.fetch(:DOCUSEAL)).and_return(true)
    allow_any_instance_of(Event::Application).to receive(:send_contract) do |record, **args|
      expect(args.fetch(:reissue_messages)).to eq("signee" => "Corrected terms")
      Contract::FiscalSponsorship.create!(contractable: record, include_videos: false, reissue_of: args.fetch(:reissue_of))
    end
    sign_in(user)
    approve_dashboard_action("reissue_contract", contract, reissue_messages: { signee: "Corrected terms" }) do |review|
      expect(review.css("a").map { |link| link["href"] }).to include(contracts_admin_index_path(contract_id: contract.id))
      expect(review.text).to include("Corrected terms")
    end
    expect(contract.reload).to be_voided
    expect(contract.reissued_contract).to be_present
  end

  it "issues a standalone virtual card to the reviewer after approval" do
    user.update!(birthday: 25.years.ago.to_date, phone_number_verification_bypassed: true)
    cardholder = create(:stripe_cardholder, user:)
    service = instance_double(StripeCardService::Create)
    allow(AdminMcp::ActionRegistry).to receive(:provider_available?).with(Stripe.api_key).and_return(true)
    expect(StripeCardService::Create).to receive(:new).with(current_user: user, ip_address: anything, event_id: event.id, card_type: "virtual").and_return(service)
    expect(service).to receive(:run) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder, card_type: :virtual) }
    sign_in(user)
    approve_dashboard_action("issue_standalone_card", event) do |review|
      expect(review.text).to include("Issues a virtual card to the signed-in reviewer")
    end
    expect(event.stripe_cards.sole.user).to eq(user)
  end

  it "activates only the reviewer's own non-replacement physical standalone card" do
    design = StripeCard::PersonalizationDesign.create!(event:, color: :black, stripe_status: "active")
    card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:), card_type: :physical, stripe_status: "inactive",
                  personalization_design: design, stripe_shipping_name: user.name, stripe_shipping_address_line1: "100 Main Street",
                  stripe_shipping_address_city: "New York", stripe_shipping_address_country: "US", stripe_shipping_address_postal_code: "10001")
    params = { action_name: "activate_standalone_card", target_type: "StripeCard", target_id: card.id, parameters: { last4: "1234" } }
    tool("request_actions", actions: [params], idempotency_key: "wrong-last4", reason: "Activate my card")
    expect(JSON.parse(response.parsed_body.dig("result", "content", 0, "text"))).to include("error" => "not_authorized")
    allow(AdminMcp::ActionRegistry).to receive(:provider_available?).with(Stripe.api_key).and_return(true)
    allow_any_instance_of(StripeCard).to receive(:defrost!).with(log_activity: false) { |record| record.update!(stripe_status: "active") }
    sign_in(user)
    approve_dashboard_action("activate_standalone_card", card, last4: card.last4) do |review|
      expect(review.text).to include("Initially activated", "inactive")
    end
    expect(card.reload).to be_initially_activated
    expect(card).to be_active
  end

  it "discloses unavailable providers before approval on non-demo records" do
    sign_in(user)
    batch = request_actions([{ action_name: "issue_standalone_card", target_type: "Event", target_id: event.id }])
    get admin_mcp_approval_path(batch.fetch("batch_id"))
    expect(response.body).to include("Provider unavailable", "It will not perform this operation")
    expect do
      post approve_admin_mcp_approval_path(batch.fetch("batch_id"))
    end.not_to change(StripeCard, :count)
  end

  it "issues and activates standalone demo cards without calling Stripe" do
    source = create(:event, slug: AdminMcp::DemoProvider::SOURCE_SLUG)
    sign_in(user)
    expect(StripeCardService::Create).not_to receive(:new)
    approve_dashboard_action("issue_standalone_card", source) do |review|
      expect(review.text).to include("Requested provider mode:", "Local demo adapter", "Execution effect:", "The signed-in person who approves this request")
    end
    expect(source.stripe_cards.sole).to have_attributes(user:, stripe_status: "active", card_type: "virtual")

    card_id = StripeCard.insert_all!([{
                                       event_id: source.id, stripe_cardholder_id: user.reload.stripe_cardholder.id, stripe_id: AdminMcp::DemoProvider::STANDALONE_ACTIVATION_CARD,
      card_type: "physical", stripe_status: "inactive", last4: "0000",
                                     }]).rows.sole.sole
    card = StripeCard.find(card_id)
    approve_dashboard_action("activate_standalone_card", card, last4: "0000") do |review|
      expect(review.text).to include("Local demo adapter", "inactive")
    end
    expect(card.reload).to have_attributes(initially_activated: true, stripe_status: "active")
  end

  it "queues local contract reissue mail and audits the intended party" do
    allow(User).to receive(:system_user).and_return(user)
    applicant = create(:user, email: AdminMcp::DemoProvider::DEMO_OWNER)
    application = create(:event_application, user: applicant, name: "Admin MCP Demo reissue application", aasm_state: "approved")
    contract = Contract::FiscalSponsorship.create!(contractable: application, include_videos: false)
    contract.parties.create!(user: applicant, role: :signee)
    sign_in(user)

    expect do
      approve_dashboard_action("reissue_contract", contract, reissue_messages: { signee: "Updated terms" }) do |review|
        expect(review.text).to include("Local demo adapter")
      end
    end.to have_enqueued_mail(Contract::PartyMailer, :reissued)
    expect(contract.reload).to be_voided
    expect(contract.reissued_contract).to be_sent
    expect(AdminMcp::AuditLog.find_by!(action_name: "reissue_contract").after_state).to include(
      "delivery_status" => "queued", "audit_recipient" => include(applicant.email)
    )
  end
end
