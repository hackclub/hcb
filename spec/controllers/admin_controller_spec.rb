# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController do
  include SessionSupport

  describe "#event_create" do
    it "creates a frozen non-demo organization even when demo mode is requested" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      post :event_create, params: {
        name: "New organization",
        organizer_email: "",
        point_of_contact_id: admin.id,
        country: "US",
        plan: Event::Plan::Standard.name,
        tags: [""],
        demo_mode: "1"
      }

      expect(flash[:error]).to be_nil
      expect(response).to redirect_to(events_admin_index_path)
      expect(Event.find_by!(name: "New organization")).to have_attributes(demo_mode: false, financially_frozen: true)
    end
  end

  describe "#index" do
    render_views

    it "shows what the next weekly charge collects in the admin redesign" do
      admin = create(:user, :make_admin)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      create_session(admin, verified: true)

      create(:fee, amount_cents_as_decimal: 1234.5)
      create(:fee, amount_cents_as_decimal: 100)
      # Already paid, so nothing is left to collect.
      paid = create(:fee, amount_cents_as_decimal: 999_00).event
      create(:canonical_event_mapping, event: paid, canonical_transaction: create(:canonical_transaction, amount_cents: -999_00), fee: create(:fee, reason: :hack_club_fee, amount_cents_as_decimal: 0))

      get :index

      expect(response).to have_http_status(:ok)
      card = Nokogiri::HTML(response.body).at_css("#fee-revenue-this-week")
      expect(card.text).to include("Fee revenue")
      expect(card.text).to include("$13.35")
      expect(card.text.squish).to include("Collects #{Date.current.next_occurring(:monday).strftime("%A, %b %-d")}", "Orgs 2")
    end

    it "shows the last weekly collection, the average and a trend of them" do
      admin = create(:user, :make_admin)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      create_session(admin, verified: true)
      FeeRevenue.create!(amount_cents: 100_00, created_at: 2.weeks.ago)
      FeeRevenue.create!(amount_cents: 300_00, created_at: 1.week.ago)
      # Not collected yet, so it has no amount to show.
      FeeRevenue.create!(amount_cents: nil)

      get :index

      card = Nokogiri::HTML(response.body).at_css("#fee-revenue-this-week")
      expect(card.text.squish).to include("#{1.week.ago.strftime("%b %-d")} $300", "Avg / wk $200")
      series = JSON.parse(card.at_css("[data-controller='sparkline']")["data-sparkline-data-value"])
      expect(series.map { |point| point["value"] }).to eq([100_00, 300_00])
    end

    it "leaves the trend out of the fee revenue card before any fees were collected" do
      admin = create(:user, :make_admin)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      create_session(admin, verified: true)

      get :index

      card = Nokogiri::HTML(response.body).at_css("#fee-revenue-this-week")
      expect(card.text.squish).to include("Orgs 0")
      expect(card.at_css("[data-controller='sparkline']")).to be_nil
    end

    it "still redirects to the organizations list without the admin redesign" do
      create_session(create(:user, :make_admin), verified: true)

      get :index

      expect(response).to redirect_to(events_admin_index_path)
    end
  end

  describe "#set_event" do
    let(:admin) { create(:user, :make_admin) }
    let(:event) { create(:event) }
    let(:canonical_transaction) { create(:canonical_transaction) }
    let(:ledger_with_popover) { ledger_admin_index_url(exclude_top_ups: 1, popover: transaction_admin_path(canonical_transaction)) }

    before { create_session(admin, verified: true) }

    context "with the admin redesign" do
      before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

      it "returns to the list the popover was opened over, with the popover closed" do
        request.headers["Referer"] = ledger_with_popover

        post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

        expect(canonical_transaction.reload.event).to eq(event)
        expect(response).to redirect_to(ledger_admin_index_url(exclude_top_ups: 1))
        expect(flash[:success]).to eq("Mapped transaction ##{canonical_transaction.id} to #{event.name}.")
        expect(flash[:success_link]).to eq(hcb_code_path(canonical_transaction.local_hcb_code))
      end

      it "keeps a checked filter's repeated params when closing the popover" do
        request.headers["Referer"] = "#{ledger_admin_index_url}?exclude_top_ups=0&exclude_top_ups=1&popover=#{CGI.escape(transaction_admin_path(canonical_transaction))}"

        post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

        expect(response).to redirect_to("#{ledger_admin_index_url}?exclude_top_ups=0&exclude_top_ups=1")
      end

      it "reopens the popover over the list when mapping fails" do
        allow(CanonicalTransactionService::SetEvent).to receive(:new).and_raise("Mapping failed")
        request.headers["Referer"] = ledger_with_popover

        post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

        expect(canonical_transaction.reload.event).to be_nil
        expect(response).to redirect_to(ledger_with_popover)
        expect(flash[:error]).to eq("Mapping failed")
        expect(flash[:success_link]).to be_nil
      end

      it "says the transaction was unmapped when no organization is picked" do
        request.headers["Referer"] = ledger_with_popover

        post :set_event, params: { id: canonical_transaction.id, event_id: "" }

        expect(flash[:success]).to eq("Unmapped transaction ##{canonical_transaction.id}.")
      end

      it "stays on the process page when mapping from it" do
        request.headers["Referer"] = transaction_admin_url(canonical_transaction)

        post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

        expect(response).to redirect_to(transaction_admin_path(canonical_transaction))
      end

      it "ignores a referrer on another site" do
        request.headers["Referer"] = "https://example.com/admin/ledger"

        post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

        expect(response).to redirect_to(transaction_admin_path(canonical_transaction))
      end
    end

    it "removes the ledger mapping when no organization is picked" do
      post :set_event, params: { id: canonical_transaction.id, event_id: event.id }
      ledger_item = canonical_transaction.reload.ledger_item
      expect(ledger_item.reload.primary_ledger.event).to eq(event)

      post :set_event, params: { id: canonical_transaction.id, event_id: "" }

      expect(canonical_transaction.reload.event).to be_nil
      expect(ledger_item.reload.primary_mapping).to be_nil
    end

    it "goes to the process page without the admin redesign" do
      request.headers["Referer"] = ledger_with_popover

      post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

      expect(canonical_transaction.reload.event).to eq(event)
      expect(response).to redirect_to(transaction_admin_path(canonical_transaction))
      expect(flash[:success]).to be_nil
    end
  end

  describe "#pinned_cards" do
    render_views

    it "renders only the requested sidebar links and tools, in the order they were pinned, skipping unknown ids" do
      auditor = create(:user, :make_auditor)
      Flipper.enable(Admin::SidebarLayout::FLAG, auditor)
      create_session(auditor, verified: true)
      expect(Wire).not_to receive(:pending) # the Wires link's count wasn't asked for

      get :pinned_cards, params: { ids: %w[card-ledger card-gone card-pvsa card-flipper card-ledger] }

      expect(response).to have_http_status(:ok)
      ids = Nokogiri::HTML(response.body).css("turbo-frame#admin_pinned_cards .admin-pinned-grid > div").map { |card| card[:id] }
      expect(ids).to eq(%w[pinned-card-ledger pinned-card-pvsa pinned-card-flipper])
    end

    it "isn't there without the admin redesign" do
      create_session(create(:user, :make_auditor), verified: true)

      get :pinned_cards, params: { ids: %w[card-ledger] }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "#disbursement_process" do
    render_views

    it "renders mission statements for the source and destination events" do
      admin = create(:user, :make_admin)
      source_event = create(:event, description: "Source mission statement")
      destination_event = create(:event, description: "Destination mission statement")
      disbursement = create(:disbursement, source_event:, event: destination_event)

      create_session(admin, verified: true)

      get :disbursement_process, params: { id: disbursement.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Source mission statement")
      expect(response.body).to include("Destination mission statement")
      expect(response.body).to include("Approval history")
      expect(response.body).to include("No approval attempts recorded.")
    end

    it "renders each approval attempt in the approval history" do
      viewer = create(:user, :make_admin)
      approver = create(:user, :make_admin)
      impersonated_admin = create(:user, :make_admin)
      impersonator = create(:user, :make_admin)
      disbursement = create(:disbursement)

      request_context = Governance::RequestContext.create!(
        user: impersonated_admin,
        impersonator:,
        authentication_session: create(:user_session, user: impersonated_admin),
        request_id: SecureRandom.uuid,
        ip_address: "127.0.0.1",
        user_agent: "RSpec",
        controller_name: "admin",
        action_name: "disbursement_approve",
        http_method: "POST",
        path: "/admin/disbursement_approve",
        occurred_at: Time.current
      )

      create_attempt = ->(user:, created_at:, **attributes) do
        Governance::Admin::Transfer::ApprovalAttempt.create!(
          transfer: disbursement,
          user:,
          limit: Governance::Admin::Transfer::Limit.find_by(user:) || create(:governance_admin_transfer_limit, user:),
          attempted_amount_cents: 123_45,
          current_limit_amount_cents: 1_000_00,
          current_limit_used_amount_cents: 950_00,
          current_limit_remaining_amount_cents: 50_00,
          current_limit_window_started_at: created_at - 1.day,
          current_limit_window_ended_at: created_at,
          created_at:,
          **attributes
        )
      end

      create_attempt.call(user: approver, result: :approved, created_at: 3.hours.ago)
      create_attempt.call(user: approver, result: :redundantly_approved, created_at: 2.hours.ago)
      create_attempt.call(user: impersonated_admin, result: :denied, denial_reason: :impersonation, request_context:, created_at: 1.hour.ago)

      create_session(viewer, verified: true)

      get :disbursement_process, params: { id: disbursement.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("No approval attempts recorded.")

      rows = Nokogiri::HTML(response.body)
                     .xpath("//section[h4[normalize-space()='Approval history']]//tbody/tr")
                     .map { |row| row.text.squish }

      expect(rows.size).to eq(3)

      # Newest first
      expect(rows[0]).to include("Denied", "$123.45", "Attempted during an impersonation session", "Impersonated by #{impersonator.initial_name}", impersonated_admin.initial_name)
      expect(rows[1]).to include("Re-approved", "$123.45", "Already approved by this admin", approver.initial_name)
      expect(rows[2]).to include("Approved", "$123.45", approver.initial_name)
      expect(rows[2]).not_to include("Re-approved", "Denied")
    end
  end

  describe "#ach_approve" do
    it "records a single approval attempt" do
      limit = create(:governance_admin_transfer_limit)
      ach_transfer = create(:ach_transfer, scheduled_on: 1.week.from_now, event: create(:event, :with_positive_balance))

      create_session(limit.user, verified: true)

      post :ach_approve, params: { id: ach_transfer.id }

      expect(flash[:error]).to be_nil
      expect(ach_transfer.reload).to be_scheduled
      expect(ach_transfer.approval_attempts.pluck(:result)).to eq(["approved"])
    end

    it "does not approve when the admin exceeds their limit" do
      limit = create(:governance_admin_transfer_limit, amount_cents: 1)
      ach_transfer = create(:ach_transfer, scheduled_on: 1.week.from_now, event: create(:event, :with_positive_balance))

      create_session(limit.user, verified: true)

      post :ach_approve, params: { id: ach_transfer.id }

      expect(flash[:error]).to be_present
      expect(ach_transfer.reload).to be_pending
      expect(ach_transfer.approval_attempts.pluck(:result)).to eq(["denied"])
    end
  end

  describe "#ach_send_realtime" do
    before do
      allow(ColumnService).to receive(:post).with(/\/account-numbers\z/, anything).and_return(
        { "id" => "acno_1234", "account_number" => "1234", "routing_number" => "1234", "bic" => "1234" }
      )
      allow(ColumnService).to receive(:post).with("/counterparties", anything).and_return({ "id" => "cpty_1234" })
      allow(ColumnService).to receive(:post).with("/transfers/realtime", anything).and_return({ "id" => "rttr_1234" })
    end

    it "sends the transfer and records a single approval attempt" do
      limit = create(:governance_admin_transfer_limit)
      ach_transfer = create(:ach_transfer, event: create(:event, :with_positive_balance))

      create_session(limit.user, verified: true)

      post :ach_send_realtime, params: { id: ach_transfer.id }

      expect(flash[:error]).to be_nil
      expect(ach_transfer.reload).to be_in_transit
      expect(ach_transfer).to be_realtime
      expect(ach_transfer.approval_attempts.pluck(:result)).to eq(["approved"])
    end

    it "does not send when the admin exceeds their limit" do
      limit = create(:governance_admin_transfer_limit, amount_cents: 1)
      ach_transfer = create(:ach_transfer, event: create(:event, :with_positive_balance))

      create_session(limit.user, verified: true)

      post :ach_send_realtime, params: { id: ach_transfer.id }

      expect(flash[:error]).to be_present
      expect(ach_transfer.reload).to be_pending
      expect(ColumnService).not_to have_received(:post).with("/transfers/realtime", anything)
      expect(ach_transfer.approval_attempts.pluck(:result)).to eq(["denied"])
    end
  end

  describe "#ledger_item" do
    it "redirects a raw database id to the ledger item's hashid page" do
      admin = create(:user, :make_admin)
      item = create(:ledger_item)

      create_session(admin, verified: true)

      get :ledger_item, params: { id: item.id }

      expect(response).to redirect_to("/transactions/#{item.hashid}")
    end

    it "404s for an unknown id" do
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      expect { get :ledger_item, params: { id: 0 } }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "#ledger_items" do
    render_views

    it "keeps the unmapped filter when searching" do
      admin = create(:user, :make_admin)
      create(:ledger_item, :with_primary_ledger, custom_memo: "Searchable mapped memo")
      create(:ledger_item, custom_memo: "Searchable unmapped memo")

      create_session(admin, verified: true)

      get :ledger_items, params: { q: "Searchable", unmapped: "1" }

      expect(response.body).to include("Searchable unmapped memo")
      expect(response.body).not_to include("Searchable mapped memo")

      get :ledger_items, params: { q: "Searchable", unmapped: "0" }

      expect(response.body).to include("Searchable unmapped memo")
      expect(response.body).to include("Searchable mapped memo")
    end

    it "keeps the non-zero filter when searching" do
      admin = create(:user, :make_admin)
      # An item's amount is recomputed from its transactions on save, so set it
      # directly.
      create(:ledger_item, custom_memo: "Searchable zero memo").update_column(:amount_cents, 0)
      create(:ledger_item, custom_memo: "Searchable nonzero memo").update_column(:amount_cents, 500)

      create_session(admin, verified: true)

      get :ledger_items, params: { q: "Searchable", unmapped: "0", nonzero: "1" }

      expect(response.body).to include("Searchable nonzero memo")
      expect(response.body).not_to include("Searchable zero memo")

      get :ledger_items, params: { q: "Searchable", unmapped: "0" }

      expect(response.body).to include("Searchable nonzero memo")
      expect(response.body).to include("Searchable zero memo")
    end
  end

  describe "#reimbursements" do
    it "shows pending reports oldest first, then closed reports newest first" do
      admin = create(:user, :make_admin)
      report = ->(state, requested_days_ago) do
        create(:reimbursement_report, inviter: admin).tap do |r|
          r.update_columns(aasm_state: state, reimbursement_requested_at: requested_days_ago.days.ago)
        end
      end

      closed_old = report.call("reimbursed", 10)
      open_new = report.call("submitted", 1)
      closed_new = report.call("reimbursement_approved", 2)
      open_old = report.call("submitted", 3)

      create_session(admin, verified: true)

      get :reimbursements

      expect(controller.instance_variable_get(:@reports).to_a).to eq([open_old, open_new, closed_new, closed_old])
    end
  end

  describe "#fee_revenues" do
    render_views

    it "lists every organization with an uncharged fee balance and totals them" do
      admin = create(:user, :make_admin)
      fronted_org = create(:event, name: "Fronted Org", plan_type: Event::Plan::Standard)
      donation = create(:canonical_pending_transaction, amount_cents: 100_00, fronted: true)
      create(:canonical_pending_event_mapping, canonical_pending_transaction: donation, event: fronted_org)
      settled_org = create(:event, name: "Settled Org")
      create(:fee, canonical_event_mapping: nil, memo: "Revenue fee", event: settled_org, reason: :revenue, amount_cents_as_decimal: 5_00)

      create_session(admin, verified: true)

      get :fee_revenues

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Uncharged Fee Balance: $12.00")
      expect(response.body).to include("Fronted Org", "Settled Org")
    end
  end

  def create_sent_wise_transfer(event:, user:, wise_id: "1234567", usd_amount_cents: 130_00)
    WiseTransfer.create!(
      event:,
      user:,
      aasm_state: "sent",
      amount_cents: 100_00,
      currency: "GBP",
      recipient_country: "GB",
      recipient_name: "Fiona Hackworth",
      recipient_email: "fiona@example.com",
      payment_for: "Speaker fee",
      recipient_birthday: "01/15/1990",
      # Both are required once the transfer has been sent.
      wise_id:,
      wise_recipient_id: "0199a1f0-7c3a-4a0b-9b2e-6d1f8a3c5e47",
      sent_at: 1.day.ago,
      # Set so the after_create hook skips generate_quote!, which would
      # otherwise reach for a live exchange rate.
      quoted_usd_amount_cents: usd_amount_cents,
      usd_amount_cents:
    )
  end

  def wise_refund(amount_cents:, memo:, company_id: WiseTransfer::ACH_COMPANY_ID)
    transaction_id = "acht_#{SecureRandom.hex(8)}"
    company_name, _, company_entry_description = memo.rpartition(" ")
    # Stubbed at the HTTP level: the memo reads the transfer through
    # `ColumnService.ach_transfer`, while `RawColumnTransaction#ach_company_id`
    # reads it through `#remote_object`, and both end up on this endpoint.
    stub_request(:get, "https://api.column.com/transfers/ach/#{transaction_id}")
      .to_return_json(status: 200, body: { company_id:, company_name:, company_entry_description: })

    RawColumnTransaction.create!(amount_cents:, date_posted: Date.current, column_transaction: { "transaction_id" => transaction_id }).canonical_transaction
  end

  def deposited_wise_transfer(**attrs)
    wise_transfer = create_sent_wise_transfer(event: create(:event), user: create(:user), **attrs)
    outgoing = create(:canonical_transaction, amount_cents: -wise_transfer.usd_amount_cents)
    CanonicalPendingTransactionService::Settle.new(canonical_transaction: outgoing, canonical_pending_transaction: wise_transfer.canonical_pending_transaction).run!
    wise_transfer.tap { |t| t.update!(aasm_state: "deposited") }
  end

  describe "#set_wise_transfer" do
    it "maps the canonical transaction's ledger item onto the transfer's event ledger" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      canonical_transaction = create(:canonical_transaction, amount_cents: -130_00)

      create_session(admin, verified: true)

      post :set_wise_transfer, params: { id: canonical_transaction.id, wise_transfer_id: wise_transfer.id }

      expect(wise_transfer.reload).to be_deposited
      expect(canonical_transaction.reload.event).to eq(event)
      expect(canonical_transaction.ledger_item.primary_ledger).to eq(event.ledger)
      expect(canonical_transaction.ledger_item.primary_mapping.mapped_by).to eq(admin)
    end

    it "refuses auditors, who only get read access" do
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: create(:user))
      debit = create(:canonical_transaction, amount_cents: -130_00)
      create_session(create(:user, :make_auditor), verified: true)

      post :set_wise_transfer, params: { id: debit.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to eq("Only admins can map Wise transfers.")
      expect(wise_transfer.reload).to be_sent
      expect(debit.reload.canonical_event_mapping).to be_nil
    end

    it "shows an error when no Wise transfer was picked" do
      admin = create(:user, :make_admin)
      outgoing = create(:canonical_transaction, amount_cents: -130_00)
      create_session(admin, verified: true)

      post :set_wise_transfer, params: { id: outgoing.id, wise_transfer_id: "" }

      expect(response).to redirect_to(transaction_admin_path(outgoing))
      expect(flash[:error]).to be_present
    end

    it "reopens the popover over the list when mapping fails in the admin redesign" do
      admin = create(:user, :make_admin)
      outgoing = create(:canonical_transaction, amount_cents: -130_00)
      create_session(admin, verified: true)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      ledger_with_popover = ledger_admin_index_url(popover: transaction_admin_path(outgoing))
      request.headers["Referer"] = ledger_with_popover

      post :set_wise_transfer, params: { id: outgoing.id, wise_transfer_id: "" }

      expect(response).to redirect_to(ledger_with_popover)
      expect(flash[:error]).to be_present
    end

    it "lets an unexpected error raise, rather than showing it to the admin as if they could fix it" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      outgoing = create(:canonical_transaction, amount_cents: -130_00)
      create_session(admin, verified: true)
      allow_any_instance_of(CanonicalPendingTransactionService::Settle).to receive(:run!).and_raise("boom")

      expect {
        post :set_wise_transfer, params: { id: outgoing.id, wise_transfer_id: wise_transfer.id }
      }.to raise_error(RuntimeError, "boom")

      expect(wise_transfer.reload).to be_sent
      expect(outgoing.reload.canonical_event_mapping).to be_nil
    end

    it "refuses an incoming transaction, which can't be the transfer's debit" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      incoming = create(:canonical_transaction, amount_cents: 130_00)
      create_session(admin, verified: true)

      post :set_wise_transfer, params: { id: incoming.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to match(/outgoing/)
      expect(wise_transfer.reload).to be_sent
      expect(incoming.reload.canonical_event_mapping).to be_nil
    end

    it "refuses to move a debit from the transfer it paid for onto another one" do
      admin = create(:user, :make_admin)
      first = create_sent_wise_transfer(event: create(:event), user: admin, wise_id: "1111111")
      second = create_sent_wise_transfer(event: create(:event), user: admin, wise_id: "2222222")
      debit = create(:canonical_transaction, amount_cents: -130_00)
      create_session(admin, verified: true)
      post :set_wise_transfer, params: { id: debit.id, wise_transfer_id: first.id }
      expect(first.reload).to be_deposited

      post :set_wise_transfer, params: { id: debit.id, wise_transfer_id: second.id }

      expect(flash[:error]).to match(/already mapped to Wise transfer ##{first.id}/)
      expect(second.reload).to be_sent
      expect(second.canonical_pending_transaction).not_to be_settled
      expect(debit.reload.hcb_code).to eq(first.hcb_code)
    end

    it "refuses a transfer that isn't waiting for its debit" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      wise_transfer.mark_failed!("Wise cancelled it", not_debited: true)
      debit = create(:canonical_transaction, amount_cents: -130_00)
      create_session(admin, verified: true)

      post :set_wise_transfer, params: { id: debit.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to match(/is failed, so it isn't waiting/)
      expect(debit.reload.canonical_event_mapping).to be_nil
      expect(wise_transfer.reload.canonical_pending_transaction).not_to be_settled
    end

    it "keeps the transfer's HCB code when the transaction is remapped" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      canonical_transaction = create(:canonical_transaction, amount_cents: -130_00)

      create_session(admin, verified: true)

      post :set_wise_transfer, params: { id: canonical_transaction.id, wise_transfer_id: wise_transfer.id }
      post :set_event, params: { id: canonical_transaction.id, event_id: event.id }

      expect(canonical_transaction.reload.hcb_code).to eq(wise_transfer.hcb_code)
    end
  end

  describe "#transaction" do
    render_views

    it "suggests the Wise transfer a refund names and offers the return search" do
      admin = create(:user, :make_admin)
      wise_transfer = deposited_wise_transfer
      returned = wise_refund(amount_cents: 127_50, memo: "WISE INC 4567REFUND")

      create_session(admin, verified: true)

      get :transaction, params: { id: returned.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Suggested Wise return")
      expect(response.body).to include("Map as return of Wise transfer ##{wise_transfer.id}")
      expect(response.body).to include("Map to a Wise transfer return")
      expect(response.body).to include(wise_transfer_return_search_admin_index_path(canonical_transaction_id: returned.id))
    end

    it "suggests the refunded transfer and offers the return search in the redesigned layout too" do
      admin = create(:user, :make_admin)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      wise_transfer = deposited_wise_transfer(wise_id: "987567568")
      wise_transfer.mark_failed!("Account closed")
      returned = wise_refund(amount_cents: 127_50, memo: "WISE INC 7568REFUND")

      create_session(admin, verified: true)

      get :transaction, params: { id: returned.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("admin-app")
      expect(response.body).to include("Suggested Wise return")
      expect(response.body).to include("Map as return of Wise transfer ##{wise_transfer.id}")
      expect(response.body).to include('value="Account closed"')
      expect(response.body).to include("Map to a Wise transfer return")
      expect(response.body).to include(wise_transfer_return_search_admin_index_path(canonical_transaction_id: returned.id))
    end

    it "prefills the failure reason when ops already marked the suggested transfer failed" do
      admin = create(:user, :make_admin)
      wise_transfer = deposited_wise_transfer(wise_id: "987567568")
      wise_transfer.mark_failed!("Account closed")
      returned = wise_refund(amount_cents: 127_50, memo: "WISE INC 7568REFUND")

      create_session(admin, verified: true)

      get :transaction, params: { id: returned.id }

      expect(response.body).to include("Map as return of Wise transfer ##{wise_transfer.id}")
      expect(response.body).to include('value="Account closed"')
    end

    it "warns in the confirmation when the suggested transfer's amount is far from the refund's" do
      wise_transfer = deposited_wise_transfer(wise_id: "987567568", usd_amount_cents: 900_00)
      returned = wise_refund(amount_cents: 127_50, memo: "WISE INC 7568REFUND")
      create_session(create(:user, :make_admin), verified: true)

      get :transaction, params: { id: returned.id }

      expect(response.body).to include("Map as return of Wise transfer ##{wise_transfer.id}")
      expect(response.body).to include("$127.50 isn&#39;t within 15% of the $900.00 this transfer sent")
      expect(response.body).not_to include("Wise&#39;s ACH account")
    end

    it "warns in the confirmation when the suggested transfer already has a refund mapped" do
      admin = create(:user, :make_admin)
      wise_transfer = deposited_wise_transfer(wise_id: "987567568")
      first_refund = wise_refund(amount_cents: 127_50, memo: "THE HACK FOUNDAT 7568REFUND")
      create_session(admin, verified: true)
      post :set_wise_transfer_return, params: { id: first_refund.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
      second_refund = wise_refund(amount_cents: 127_50, memo: "THE HACK FOUNDAT 7568REFUND")

      get :transaction, params: { id: second_refund.id }

      expect(response.body).to include("Map as return of Wise transfer ##{wise_transfer.id}")
      expect(response.body).to include("already has a refund mapped")
      expect(response.body).to include("transaction ##{first_refund.id}")
    end

    it "suggests the sent transfer for an outgoing ACH from Wise of the same amount" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      outgoing = wise_refund(amount_cents: -wise_transfer.usd_amount_cents, memo: "WISE US INC TRANSFER")
      create_session(admin, verified: true)

      get :transaction, params: { id: outgoing.id }

      expect(controller.instance_variable_get(:@suggested_wise_mapping)).to eq(wise_transfer)
    end

    it "doesn't suggest a sent transfer for an outgoing ACH that isn't from Wise" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      outgoing = wise_refund(amount_cents: -wise_transfer.usd_amount_cents, memo: "WISE US INC TRANSFER", company_id: "123456789")
      create_session(admin, verified: true)

      get :transaction, params: { id: outgoing.id }

      expect(controller.instance_variable_get(:@suggested_wise_mapping)).to be_nil
    end

    it "offers outgoing Wise transfers, not returns, for an outgoing transaction" do
      admin = create(:user, :make_admin)
      outgoing = create(:canonical_transaction, amount_cents: -130_00, transaction_source: create(:raw_plaid_transaction))

      create_session(admin, verified: true)

      get :transaction, params: { id: outgoing.id }

      expect(response.body).to include("Map to a Wise transfer")
      expect(response.body).not_to include("Map to a Wise transfer return")
    end

    def suggested_return_for(memo:, amount_cents:, company_id: WiseTransfer::ACH_COMPANY_ID)
      admin = create(:user, :make_admin)
      returned = wise_refund(amount_cents:, memo:, company_id:)
      create_session(admin, verified: true)

      get :transaction, params: { id: returned.id }

      controller.instance_variable_get(:@suggested_wise_return)
    end

    it "matches a refund to the transfer whose Wise ID ends in the memo's 4 digits" do
      expected = deposited_wise_transfer(wise_id: "987567568")
      deposited_wise_transfer(wise_id: "1111111") # same amount, different Wise ID

      expect(suggested_return_for(memo: "THE HACK FOUNDAT 7568REFUND", amount_cents: 120_00)).to eq(expected)
    end

    it "matches a refund to the transfer whose full Wise ID the memo names" do
      expected = deposited_wise_transfer(wise_id: "2456663805")
      deposited_wise_transfer(wise_id: "1111113805") # same last 4 digits

      expect(suggested_return_for(memo: "THE HACK FOUNDAT 2456663805", amount_cents: 120_00)).to eq(expected)
    end

    it "matches a Wise ID anywhere in the memo" do
      expected = deposited_wise_transfer(wise_id: "987567568")

      expect(suggested_return_for(memo: "WISE 7568 REFUND US", amount_cents: 120_00)).to eq(expected)
    end

    it "doesn't suggest a transfer for an ACH that isn't from Wise, even if its memo names one" do
      deposited_wise_transfer(wise_id: "987567568")

      expect(suggested_return_for(memo: "THE HACK FOUNDAT 7568REFUND", amount_cents: 120_00, company_id: "123456789")).to be_nil
    end

    it "narrows Wise ID matches by amount" do
      deposited_wise_transfer(wise_id: "11111679", usd_amount_cents: 500_00)
      expected = deposited_wise_transfer(wise_id: "22221679", usd_amount_cents: 130_00)

      expect(suggested_return_for(memo: "WISE INC 1679REFUND", amount_cents: 128_00)).to eq(expected)
    end

    it "doesn't suggest a transfer when the memo's Wise ID matches none" do
      deposited_wise_transfer(wise_id: "1111111")

      expect(suggested_return_for(memo: "THE HACK FOUNDAT 7568REFUND", amount_cents: 130_00)).to be_nil
    end

    it "doesn't suggest a transfer by amount alone" do
      deposited_wise_transfer(wise_id: "1111111")

      expect(suggested_return_for(memo: "WISE US INC REFUND", amount_cents: 130_00)).to be_nil
    end

    it "doesn't suggest a transfer once the refund is mapped to one" do
      admin = create(:user, :make_admin)
      wise_transfer = deposited_wise_transfer(wise_id: "987567568")
      returned = wise_refund(amount_cents: 127_50, memo: "THE HACK FOUNDAT 7568REFUND")
      create_session(admin, verified: true)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
      get :transaction, params: { id: returned.id }

      expect(wise_transfer.reload).to be_failed
      expect(controller.instance_variable_get(:@suggested_wise_return)).to be_nil
      expect(response.body).not_to include("Suggested Wise return")
    end
  end

  describe "#wise_transfer_return_search" do
    def search(memo:, amount_cents: 127_50, q: nil)
      returned = wise_refund(amount_cents:, memo:)
      create_session(create(:user, :make_admin), verified: true)
      get :wise_transfer_return_search, params: { canonical_transaction_id: returned.id, q: }.compact, format: :json
      JSON.parse(response.body).map { |option| option["value"].to_i }
    end

    it "lists only the recommended transfers until something is typed: Wise ID matches first, then about the amount" do
      by_wise_id = deposited_wise_transfer(wise_id: "55554101", usd_amount_cents: 900_00)
      close = deposited_wise_transfer(usd_amount_cents: 130_00)
      closer = deposited_wise_transfer(usd_amount_cents: 128_00)
      deposited_wise_transfer(usd_amount_cents: 500_00) # too far off
      deposited_wise_transfer(usd_amount_cents: 127_00).update!(sent_at: 1.year.ago) # too old
      create_sent_wise_transfer(event: create(:event), user: create(:user), usd_amount_cents: 127_00) # not deposited yet

      expect(search(memo: "WISE INC 4101REFUND")).to eq([by_wise_id.id, closer.id, close.id])
      expect(search(memo: "WISE INC REFUND")).to eq([closer.id, close.id])
    end

    it "includes the failure reason of transfers ops already marked failed, so the form can prefill it" do
      failed = deposited_wise_transfer(wise_id: "33334101", usd_amount_cents: 130_00)
      failed.mark_failed!("Account closed")
      returned = wise_refund(amount_cents: 127_50, memo: "WISE INC 4101REFUND")
      create_session(create(:user, :make_admin), verified: true)

      get :wise_transfer_return_search, params: { canonical_transaction_id: returned.id }, format: :json

      option = JSON.parse(response.body).find { |o| o["value"] == failed.id.to_s }
      expect(option["return_reason"]).to eq("Account closed")
      expect(option["warning"]).to be_nil
    end

    it "flags transfers that already have a refund mapped" do
      wise_transfer = deposited_wise_transfer(wise_id: "44444101", usd_amount_cents: 130_00)
      first_refund = wise_refund(amount_cents: 127_50, memo: "WISE INC 4101REFUND")
      create_session(create(:user, :make_admin), verified: true)
      post :set_wise_transfer_return, params: { id: first_refund.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
      second_refund = wise_refund(amount_cents: 127_50, memo: "WISE INC 4101REFUND")

      get :wise_transfer_return_search, params: { canonical_transaction_id: second_refund.id }, format: :json

      option = JSON.parse(response.body).find { |o| o["value"] == wise_transfer.id.to_s }
      expect(option["sublabel"]).to include("refund already mapped")
      expect(option["warning"]).to include("transaction ##{first_refund.id}")
    end

    it "warns about a transfer that doesn't look like the refund's instead of hiding it" do
      far_off = deposited_wise_transfer(wise_id: "77774101", usd_amount_cents: 900_00)
      returned = create(:canonical_transaction, amount_cents: 127_50) # not from Wise's ACH account
      mapped_to = create(:event)
      create(:canonical_event_mapping, canonical_transaction: returned, event: mapped_to)
      create_session(create(:user, :make_admin), verified: true)

      get :wise_transfer_return_search, params: { canonical_transaction_id: returned.id, q: "77774101" }, format: :json

      option = JSON.parse(response.body).find { |o| o["value"] == far_off.id.to_s }
      expect(option["warning"]).to include("didn't come from Wise's ACH account")
      expect(option["warning"]).to include("$127.50 isn't within 15% of the $900.00 this transfer sent")
      expect(option["warning"]).to include("mapped to #{mapped_to.name}, and this will move it to #{far_off.event.name}")
    end

    it "searches every transfer with a mapped debit by ID, Wise ID, or recipient" do
      old = deposited_wise_transfer(wise_id: "99887766", usd_amount_cents: 900_00).tap { |t| t.update!(sent_at: 2.years.ago) }
      other = deposited_wise_transfer(wise_id: "1111111", usd_amount_cents: 900_00)
      sent = create_sent_wise_transfer(event: create(:event), user: create(:user), wise_id: "22887766")

      expect(search(memo: "WISE INC REFUND", q: "7766")).to eq([old.id])
      expect(search(memo: "WISE INC REFUND", q: "##{other.id}")).to include(other.id)
      expect(search(memo: "WISE INC REFUND", q: "fiona")).to contain_exactly(old.id, other.id)
      expect(search(memo: "WISE INC REFUND", q: "##{sent.id}")).not_to include(sent.id)
    end

    it "leaves out transfers that failed without being debited" do
      undebited = create_sent_wise_transfer(event: create(:event), user: create(:user), wise_id: "66664101")
      undebited.mark_failed!("Wise cancelled it", not_debited: true)

      expect(search(memo: "WISE INC 4101REFUND")).to be_empty
      expect(search(memo: "WISE INC REFUND", q: "##{undebited.id}")).to be_empty
    end
  end

  describe "#set_wise_transfer_return" do
    def map_outgoing!(wise_transfer)
      outgoing = create(:canonical_transaction, amount_cents: -130_00)
      post :set_wise_transfer, params: { id: outgoing.id, wise_transfer_id: wise_transfer.id }
      expect(wise_transfer.reload).to be_deposited
      outgoing.reload
    end

    it "nets the returned funds against the original transfer and marks it failed" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      create_session(admin, verified: true)
      outgoing = map_outgoing!(wise_transfer)
      returned = create(:canonical_transaction, amount_cents: 127_50, memo: "WISE US INC REFUND")

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }

      expect(flash[:error]).to be_nil
      returned.reload
      expect(returned.event).to eq(event)
      expect(returned.hcb_code).to eq(wise_transfer.hcb_code)
      expect(returned.ledger_item).to eq(outgoing.ledger_item)
      expect(returned.fee.reason).to eq("transfer_returned")
      expect(returned.ledger_item.reload.amount_cents).to eq(-2_50)

      expect(wise_transfer.reload).to be_failed
      expect(wise_transfer.return_reason).to eq("Account closed")
      # The pending transaction already settled, so it must not also be declined.
      expect(wise_transfer.canonical_pending_transaction.reload).not_to be_declined
    end

    context "from a popover over the ledger in the admin redesign" do
      let(:admin) { create(:user, :make_admin) }
      let(:event) { create(:event) }
      let(:wise_transfer) { create_sent_wise_transfer(event:, user: admin) }
      let(:returned) { create(:canonical_transaction, amount_cents: 127_50, memo: "WISE US INC REFUND") }
      let(:ledger_with_popover) { ledger_admin_index_url(exclude_top_ups: 1, popover: transaction_admin_path(returned)) }

      before do
        create_session(admin, verified: true)
        map_outgoing!(wise_transfer)
        Flipper.enable(Admin::SidebarLayout::FLAG, admin)
        request.headers["Referer"] = ledger_with_popover
      end

      it "returns to the list with the popover closed" do
        post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }

        expect(wise_transfer.reload).to be_failed
        expect(response).to redirect_to(ledger_admin_index_url(exclude_top_ups: 1))
        expect(flash[:success]).to eq("Mapped transaction ##{returned.id} to #{event.name}.")
      end

      it "reopens the popover when mapping fails" do
        post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: " " }

        expect(response).to redirect_to(ledger_with_popover)
        expect(flash[:error]).to match(/failure reason/)
      end
    end

    it "requires a failure reason, since it's emailed to the user" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      create_session(admin, verified: true)
      map_outgoing!(wise_transfer)
      returned = create(:canonical_transaction, amount_cents: 127_50)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: " " }

      expect(flash[:error]).to match(/failure reason/)
      expect(returned.reload.hcb_code).not_to eq(wise_transfer.hcb_code)
      expect(returned.canonical_event_mapping).to be_nil
      expect(wise_transfer.reload).to be_deposited
    end

    it "requires a failure reason for a transfer ops already marked failed without one" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      create_session(admin, verified: true)
      map_outgoing!(wise_transfer)
      wise_transfer.mark_failed!
      returned = create(:canonical_transaction, amount_cents: 127_50)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to match(/failure reason/)
      expect(returned.reload.hcb_code).not_to eq(wise_transfer.hcb_code)
    end

    it "maps a return onto a transfer ops already marked as failed, keeping its reason" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      create_session(admin, verified: true)
      map_outgoing!(wise_transfer)
      wise_transfer.mark_failed!("Recipient bank rejected it")
      returned = create(:canonical_transaction, amount_cents: 127_50)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to be_nil
      expect(returned.reload.hcb_code).to eq(wise_transfer.hcb_code)
      expect(wise_transfer.reload).to be_failed
      expect(wise_transfer.return_reason).to eq("Recipient bank rejected it")
    end

    it "replaces an earlier failure reason with the one entered on the return" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      create_session(admin, verified: true)
      map_outgoing!(wise_transfer)
      wise_transfer.mark_failed!("Recipient bank rejected it")
      returned = create(:canonical_transaction, amount_cents: 127_50)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }

      expect(flash[:error]).to be_nil
      expect(wise_transfer.reload.return_reason).to eq("Account closed")
    end

    context "when the transfer paid out a reimbursement" do
      include ActiveJob::TestHelper

      let!(:system_user) { create(:user, id: User::SYSTEM_USER_ID) }

      # Payout holdings create a pending transaction on the clearinghouse event
      # on create, so insert one directly, as other specs do.
      def attach_payout_holding(wise_transfer)
        report = create(:reimbursement_report, aasm_state: :reimbursed)
        Reimbursement::PayoutHolding.insert_all([{
                                                  reimbursement_reports_id: report.id, amount_cents: 130_00, wise_transfer_id: wise_transfer.id,
                                                  aasm_state: "sent", created_at: Time.current, updated_at: Time.current
                                                }])
        Reimbursement::PayoutHolding.find_by!(wise_transfer_id: wise_transfer.id)
      end

      it "cancels the reimbursement report once the refund is mapped, emailing the user once" do
        admin = create(:user, :make_admin)
        wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
        create_session(admin, verified: true)
        map_outgoing!(wise_transfer)
        payout_holding = attach_payout_holding(wise_transfer)
        reversed = []
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!) { |holding| reversed << holding.id }
        returned = create(:canonical_transaction, amount_cents: 127_50)

        expect {
          post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
        }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: a_hash_including(reason: "Account closed", cancelled: true), args: [])

        # Only the cancellation email, not also a "will be cancelled" one.
        mails = enqueued_jobs.select { |job| job["arguments"][0..1] == ["ReimbursementMailer", "wise_transfer_failed"] }
        expect(mails.size).to eq(1)
        expect(flash[:error]).to be_nil
        expect(wise_transfer.reload).to be_failed
        expect(reversed).to eq([payout_holding.id])
      end

      it "cancels the report when the refund arrives after ops marked the transfer failed" do
        admin = create(:user, :make_admin)
        wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
        create_session(admin, verified: true)
        map_outgoing!(wise_transfer)
        payout_holding = attach_payout_holding(wise_transfer)
        reversed = []
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!) { |holding| reversed << holding.id }

        wise_transfer.mark_failed!("Recipient bank rejected it")
        expect(reversed).to be_empty # marking it failed alone keeps the holding in the clearinghouse

        returned = create(:canonical_transaction, amount_cents: 127_50)
        expect {
          post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id }
        }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: a_hash_including(reason: "Recipient bank rejected it", cancelled: true), args: [])

        expect(reversed).to eq([payout_holding.id])
      end

      it "uses the reason entered on the return, not the earlier one, in the cancellation comment and email" do
        admin = create(:user, :make_admin)
        wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
        create_session(admin, verified: true)
        map_outgoing!(wise_transfer)
        payout_holding = attach_payout_holding(wise_transfer)
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!)
        wise_transfer.mark_failed!("Recipient bank rejected it")

        returned = create(:canonical_transaction, amount_cents: 127_50)
        expect {
          post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
        }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: a_hash_including(reason: "Account closed", cancelled: true), args: [])

        expect(wise_transfer.reload.return_reason).to eq("Account closed")
        expect(payout_holding.report.comments.sole.content).to include("returned: Account closed")

        perform_enqueued_jobs
        delivered = ActionMailer::Base.deliveries.last
        expect(delivered.to).to eq([payout_holding.report.user.email])
        expect(delivered.subject).to include("was cancelled")
        body = delivered.html_part.body.to_s
        expect(body).to include("Account closed")
        expect(body).not_to include("Recipient bank rejected it")
      end

      context "when the report can't be cancelled yet" do
        let(:admin) { create(:user, :make_admin) }
        let(:wise_transfer) { create_sent_wise_transfer(event: create(:event), user: admin) }
        let!(:payout_holding) do
          create_session(admin, verified: true)
          map_outgoing!(wise_transfer)
          attach_payout_holding(wise_transfer)
        end

        before do
          allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!).and_raise(ArgumentError, "must have settled expense payouts")
        end

        def map_refund(**params)
          refund = create(:canonical_transaction, amount_cents: 127_50)
          post :set_wise_transfer_return, params: { id: refund.id, wise_transfer_id: wise_transfer.id, **params }
          expect(flash[:error]).to be_nil
          expect(refund.reload.hcb_code).to eq(wise_transfer.hcb_code)
        end

        it "emails the failure once, however many refunds are mapped" do
          expect {
            map_refund(reason: "Account closed")
          }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
            .with(params: a_hash_including(reason: "Account closed", cancelled: false), args: [])

          expect {
            map_refund
          }.not_to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)

          expect(payout_holding.reload).to be_failed
        end

        it "doesn't repeat the failure email ops sent by marking the transfer failed" do
          expect {
            wise_transfer.mark_failed!("Recipient bank rejected it")
          }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
            .with(params: a_hash_including(cancelled: false), args: [])

          expect {
            map_refund
          }.not_to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
        end

        it "emails the cancellation when a later refund finds the report can be cancelled" do
          map_refund(reason: "Account closed")
          allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!)

          expect {
            map_refund
          }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
            .with(params: a_hash_including(reason: "Account closed", cancelled: true), args: [])
        end
      end
    end

    it "lets an unexpected error raise, and emails nobody about the failure it rolled back" do
      admin = create(:user, :make_admin)
      wise_transfer = deposited_wise_transfer
      returned = wise_refund(amount_cents: 127_50, memo: "WISE INC 4567REFUND")
      create_session(admin, verified: true)
      allow_any_instance_of(WiseTransfer).to receive(:cancel_reimbursement).and_raise("boom")

      expect {
        expect {
          post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
        }.to raise_error(RuntimeError, "boom")
      }.not_to have_enqueued_mail(WiseTransferMailer, :notify_failed)

      expect(wise_transfer.reload).to be_deposited
      expect(returned.reload.hcb_code).not_to eq(wise_transfer.hcb_code)
    end

    it "refuses to map an outgoing transaction as a return" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      create_session(admin, verified: true)
      map_outgoing!(wise_transfer)
      other = create(:canonical_transaction, amount_cents: -5_00)

      post :set_wise_transfer_return, params: { id: other.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to match(/incoming/)
      expect(other.reload.hcb_code).not_to eq(wise_transfer.hcb_code)
      expect(wise_transfer.reload).to be_deposited
    end

    it "refuses a transfer whose outgoing transaction hasn't been mapped" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      create_session(admin, verified: true)
      returned = create(:canonical_transaction, amount_cents: 130_00)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to match(/outgoing transaction/)
      expect(wise_transfer.reload).to be_sent
    end

    it "refuses auditors, who only get read access" do
      wise_transfer = deposited_wise_transfer
      returned = create(:canonical_transaction, amount_cents: 127_50)
      create_session(create(:user, :make_auditor), verified: true)

      expect {
        post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
      }.not_to have_enqueued_mail

      expect(flash[:error]).to eq("Only admins can map Wise transfers.")
      expect(wise_transfer.reload).to be_deposited
      expect(returned.reload.canonical_event_mapping).to be_nil
    end

    it "refuses a repeat of the same mapping, so a double submit can't email or cancel twice" do
      admin = create(:user, :make_admin)
      wise_transfer = create_sent_wise_transfer(event: create(:event), user: admin)
      create_session(admin, verified: true)
      map_outgoing!(wise_transfer)
      returned = create(:canonical_transaction, amount_cents: 127_50)
      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Account closed" }
      expect(flash[:error]).to be_nil

      expect {
        post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id, reason: "Something else" }
      }.not_to have_enqueued_mail

      expect(flash[:error]).to match(/already mapped as the return of Wise transfer ##{wise_transfer.id}/)
      expect(wise_transfer.reload.return_reason).to eq("Account closed")
    end

    it "refuses to move a refund from the transfer it returned onto another one" do
      admin = create(:user, :make_admin)
      first = create_sent_wise_transfer(event: create(:event), user: admin, wise_id: "1111111")
      second = create_sent_wise_transfer(event: create(:event), user: admin, wise_id: "2222222")
      create_session(admin, verified: true)
      map_outgoing!(first)
      map_outgoing!(second)
      returned = create(:canonical_transaction, amount_cents: 127_50)
      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: first.id, reason: "Account closed" }

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: second.id, reason: "Account closed" }

      expect(flash[:error]).to match(/already mapped as the return of Wise transfer ##{first.id}/)
      expect(returned.reload.hcb_code).to eq(first.hcb_code)
      expect(second.reload).to be_deposited
    end

    it "refuses a transfer that failed without being debited, since its funds were already returned" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = create_sent_wise_transfer(event:, user: admin)
      wise_transfer.mark_failed!("Wise cancelled it", not_debited: true)
      create_session(admin, verified: true)
      returned = create(:canonical_transaction, amount_cents: 130_00)

      post :set_wise_transfer_return, params: { id: returned.id, wise_transfer_id: wise_transfer.id }

      expect(flash[:error]).to match(/already has its money back/)
      expect(returned.reload.hcb_code).not_to eq(wise_transfer.hcb_code)
      expect(returned.canonical_event_mapping).to be_nil
    end
  end

  describe "#ach_start_approval" do
    render_views

    it "renders the ach transfer event's mission statement" do
      admin = create(:user, :make_admin)
      event = create(:event, :with_positive_balance, description: "Money wiring mission statement")
      ach_transfer = create(:ach_transfer, event:)

      create_session(admin, verified: true)

      get :ach_start_approval, params: { id: ach_transfer.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Money wiring mission statement")
    end

    it "shows an admin the account and routing numbers" do
      ach_transfer = create(:ach_transfer, event: create(:event, :with_positive_balance), account_number: "86753091234", routing_number: "123456780")

      create_session(create(:user, :make_admin), verified: true)

      get :ach_start_approval, params: { id: ach_transfer.id }

      expect(response.body).to include(ach_transfer.account_number, ach_transfer.routing_number)
    end

    it "renders for a non-admin auditor without the account and routing numbers" do
      ach_transfer = create(:ach_transfer, event: create(:event, :with_positive_balance), account_number: "86753091234", routing_number: "123456780")

      create_session(create(:user, :make_auditor), verified: true)

      get :ach_start_approval, params: { id: ach_transfer.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(ach_transfer.account_number)
      expect(response.body).not_to include(ach_transfer.routing_number)
    end
  end

  describe "#wire_process" do
    render_views

    it "renders for a non-admin auditor" do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      # A fixed name: the factory's Faker name can carry an apostrophe, which
      # the page HTML-escapes, so matching the raw name on the body is flaky.
      wire = create(:wire, :pending, recipient_name: "Orpheus", event: create(:event, :with_positive_balance))

      create_session(create(:user, :make_auditor), verified: true)

      get :wire_process, params: { id: wire.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Orpheus")
    end
  end

  describe "#paypal_transfer_process" do
    render_views

    it "renders for a non-admin auditor" do
      # New PayPal transfers are refused at validation, so save past it to
      # stand in for one created before that.
      paypal_transfer = PaypalTransfer.new(
        event: create(:event, :with_positive_balance),
        user: create(:user),
        amount_cents: 25_00,
        memo: "Stickers",
        payment_for: "Stickers",
        recipient_name: "Orpheus",
        recipient_email: "orpheus@example.com"
      ).tap { |transfer| transfer.save!(validate: false) }

      create_session(create(:user, :make_auditor), verified: true)

      get :paypal_transfer_process, params: { id: paypal_transfer.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Orpheus")
    end
  end

  describe "#event_search" do
    it "returns JSON options the combobox can render" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)
      event = create(:event, name: "Hack Club HQ")

      get(:event_search, params: { q: "Hack Club HQ" }, format: :json)

      expect(response).to have_http_status(:ok)
      option = JSON.parse(response.body).find { |o| o["value"] == event.id.to_s }
      expect(option).to include("value" => event.id.to_s, "sublabel" => event.slug)
    end

    it "badges options with the ID for an admin, leaving the label plain" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)
      event = create(:event, name: "Hack Club HQ")

      get(:event_search, params: { q: "Hack Club HQ" }, format: :json)

      option = JSON.parse(response.body).find { |o| o["value"] == event.id.to_s }
      expect(option).to include("label" => "Hack Club HQ", "badge" => "ID: #{event.id}")
    end

    it "never shows a non-admin auditor the ID" do
      auditor = create(:user, :make_auditor)
      create_session(auditor, verified: true)
      event = create(:event, name: "Hack Club HQ")

      get(:event_search, params: { q: "Hack Club HQ" }, format: :json)

      option = JSON.parse(response.body).find { |o| o["value"] == event.id.to_s }
      expect(option).to include("label" => "Hack Club HQ", "badge" => nil)
    end

    it "paginates results without overlap across pages" do
      stub_const("ComboboxSearchable::PAGE_SIZE", 2)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      3.times { |i| create(:event, name: "ysws #{i}") }

      get(:event_search, params: { q: "ysws", page: 1 }, format: :json)
      page1 = JSON.parse(response.body).map { |o| o["value"] }
      get(:event_search, params: { q: "ysws", page: 2 }, format: :json)
      page2 = JSON.parse(response.body).map { |o| o["value"] }

      expect(page1.size).to eq(2)
      expect(page2.size).to eq(1)
      expect(page1 & page2).to be_empty
    end

    it "clamps non-positive page numbers to the first page" do
      stub_const("ComboboxSearchable::PAGE_SIZE", 2)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      3.times { |i| create(:event, name: "ysws #{i}") }

      get(:event_search, params: { q: "ysws", page: 0 }, format: :json)

      expect(JSON.parse(response.body).size).to eq(2)
    end
  end

  describe "#user_search" do
    it "gives an admin the name, the email beneath it and the ID as a badge" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)
      user = create(:user, full_name: "Jane Doe")

      get(:user_search, params: { q: "Jane Doe" }, format: :json)

      expect(response).to have_http_status(:ok)
      option = JSON.parse(response.body).find { |o| o["value"] == user.id.to_s }
      expect(option).to include("label" => "Jane Doe", "sublabel" => user.email, "badge" => "ID: #{user.id}")
    end

    it "never shows a non-admin auditor the ID" do
      auditor = create(:user, :make_auditor)
      create_session(auditor, verified: true)
      user = create(:user, full_name: "Jane Doe")

      get(:user_search, params: { q: "Jane Doe" }, format: :json)

      option = JSON.parse(response.body).find { |o| o["value"] == user.id.to_s }
      expect(option).to include("label" => "Jane Doe", "sublabel" => user.email, "badge" => nil)
    end

    # A label with leading or trailing space never equals the trimmed input, so
    # picking that user was undone the moment the field lost focus.
    it "labels nameless and space-padded users with trimmed text" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)
      nameless = create(:user, full_name: nil)
      padded = create(:user, full_name: "Jane Doe ")

      get(:user_search, format: :json)

      options = JSON.parse(response.body).index_by { |o| o["value"] }
      expect(options[nameless.id.to_s]).to include("label" => nameless.email, "sublabel" => nil)
      expect(options[padded.id.to_s]).to include("label" => "Jane Doe", "sublabel" => padded.email)
    end

    it "paginates results without overlap across pages" do
      stub_const("ComboboxSearchable::PAGE_SIZE", 2)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      ["Searchable Personone", "Searchable Persontwo", "Searchable Personthree"].each do |name|
        create(:user, full_name: name)
      end

      get(:user_search, params: { q: "Searchable", page: 1 }, format: :json)
      page1 = JSON.parse(response.body).map { |o| o["value"] }
      get(:user_search, params: { q: "Searchable", page: 2 }, format: :json)
      page2 = JSON.parse(response.body).map { |o| o["value"] }

      expect(page1.size).to eq(2)
      expect(page1 & page2).to be_empty
    end
  end

  describe "quick searches" do
    let(:admin) { create(:user, :make_admin) }

    before { create_session(admin, verified: true) }

    describe "#users" do
      it "goes straight to the only user found" do
        user = create(:user, email: "only-match@example.com")

        get :users, params: { q: "only-match@example.com", quick: "true" }

        expect(response).to redirect_to(admin_user_path(user))
      end

      it "shows the list when more than one user is found" do
        create(:user, full_name: "Quickly Twin")
        create(:user, full_name: "Quickly Twin")

        get :users, params: { q: "Quickly Twin", quick: "true" }

        expect(response).to have_http_status(:ok)
      end

      it "shows the list without quick, even for a single match" do
        create(:user, email: "only-match@example.com")

        get :users, params: { q: "only-match@example.com" }

        expect(response).to have_http_status(:ok)
      end
    end

    describe "#events" do
      it "goes straight to the only organization found" do
        event = create(:event, name: "Singular Quick Org")

        get :events, params: { q: "Singular Quick Org", quick: "true" }

        expect(response).to redirect_to(event_path(event))
      end

      it "shows the list when nothing is found" do
        get :events, params: { q: "Nothing Matches This", quick: "true" }

        expect(response).to have_http_status(:ok)
      end

      it "shows the list for a blank search, even with only one organization" do
        create(:event, name: "Singular Quick Org")

        get :events, params: { q: "", quick: "true" }

        expect(response).to have_http_status(:ok)
      end
    end

    describe "#stripe_cards" do
      it "goes straight to the only card with those last four digits" do
        card = create(:stripe_card, :with_stripe_id, last4: "4821")
        create(:stripe_card, :with_stripe_id, last4: "1111")

        get :stripe_cards, params: { q: "4821", quick: "true" }

        expect(response).to redirect_to(stripe_card_path(card))
      end

      it "shows the list without quick, even for a single match" do
        create(:stripe_card, :with_stripe_id, last4: "4821")

        get :stripe_cards, params: { q: "4821" }

        expect(response).to have_http_status(:ok)
      end
    end
  end
end
