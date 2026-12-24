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
    let_it_be(:admin) { create(:user, :make_admin) }
    let_it_be(:event) { create(:event) }
    let_it_be(:canonical_transaction) { create(:canonical_transaction) }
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

  describe "#task_size for hackathons" do
    let(:url) { "https://dash.hackathons.hackclub.com/api/v1/stats/hackathons" }
    let(:body) { { status: { pending: { meta: { count: 7 } } } }.to_json }

    before { create_session(create(:user, :make_admin), verified: true) }

    def hackathons_size
      get :task_size, params: { task_name: "pending_hackathons_airtable" }, format: :json

      expect(response).to have_http_status(:ok)
      response.parsed_body["size"]
    end

    it "shows the pending count" do
      stub_request(:get, url).to_return(body:, headers: { "Content-Type" => "application/json" })

      expect(hackathons_size).to eq(7)
    end

    it "falls back when the request fails with an SSL error" do
      stub_request(:get, url).to_raise(OpenSSL::SSL::SSLError.new("certificate verify failed"))
      expect(Rails.error).to receive(:report).with(an_instance_of(Faraday::SSLError))

      expect(hackathons_size).to eq(AdminController::TASK_SIZE_UNAVAILABLE)
    end

    it "doesn't trust a server with a self-signed certificate" do
      key = OpenSSL::PKey::RSA.new(2048)
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = 1
      cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=dash.hackathons.hackclub.com")
      cert.public_key = key.public_key
      cert.not_before = 1.hour.ago
      cert.not_after = 1.hour.from_now
      cert.sign(key, OpenSSL::Digest.new("SHA256"))

      tcp_server = TCPServer.new("127.0.0.1", 0)
      context = OpenSSL::SSL::SSLContext.new
      context.cert = cert
      context.key = key
      server = Thread.new do
        socket = OpenSSL::SSL::SSLServer.new(tcp_server, context).accept
        socket.readpartial(4096)
        socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        socket.close
      rescue OpenSSL::SSL::SSLError
        # The client hung up on the certificate.
      end

      WebMock.disable_net_connect!(allow_localhost: true, allow: "dash.hackathons.hackclub.com")
      allow(TCPSocket).to receive(:open).and_call_original
      allow(TCPSocket).to receive(:open).with("dash.hackathons.hackclub.com", 443, any_args) { TCPSocket.new("127.0.0.1", tcp_server.addr[1]) }
      expect(Rails.error).to receive(:report).with(an_instance_of(Faraday::SSLError))

      expect(hackathons_size).to eq(AdminController::TASK_SIZE_UNAVAILABLE)
    ensure
      WebMock.disable_net_connect!(allow_localhost: true)
      server&.kill
      tcp_server&.close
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

  describe "#disbursement_reject, for one of a repayment split's transfers" do
    let(:event) { create(:event) }
    let(:sender) { create(:event) }
    let(:member) { create(:user) }
    let(:admin) { create(:user, :make_admin) }
    let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00) }
    let!(:split) do
      create(:organizer_position, user: member, event:, role: :member)
      create(:organizer_position, user: member, event: sender, role: :member)
      income = create(:canonical_transaction, event:, amount_cents: 150_00).ledger_item
      income.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
      expense = create(:canonical_transaction, event:, amount_cents: -100_00).ledger_item
      RepaymentService::Split.new(ledger_item: income.reload, amounts_by_hashid: { expense.reload.hashid => "100.00" }, created_by: member).run
    end

    def states = split.disbursements.reload.map(&:aasm_state)

    before { create_session(admin, verified: true) }

    it "rejects them all together and cancels the split" do
      post :disbursement_reject, params: { id: split.repayments.sole.id, comment: "Wrong expense" }

      expect(flash[:success]).to eq("Success")
      expect(states).to all(eq("rejected"))
      expect(split.disbursements.reload.map(&:fulfilled_by)).to all(eq(admin))
      expect(split.reload).to be_canceled
    end

    it "explains why it can't be once another has been sent, without reporting an error" do
      split.reversal.mark_in_transit!
      expect(Rails.error).not_to receive(:report)

      expect do
        post :disbursement_reject, params: { id: split.repayments.sole.id, comment: "Wrong expense" }
      end.not_to change(Comment, :count)

      expect(response).to redirect_to(disbursement_process_admin_path(split.repayments.sole.id))
      expect(flash[:error]).to eq("These transfers are rejected together, and some of them have already been sent.")
      expect(states).to contain_exactly("in_transit", "pending", "pending")
      expect(split.reload).not_to be_canceled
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

  describe "#ledger_items" do
    render_views

    [false, true].each do |sidebar|
      it "names each item's ledger and links to its process page#{" in the admin redesign" if sidebar}" do
        admin = create(:user, :make_admin)
        create(:governance_admin_transfer_limit, user: admin)
        Flipper.enable(:admin_sidebar_layout_2026_12_09, admin) if sidebar
        event = create(:event, name: "Ledger items spec event")
        card_grant = create(:card_grant, sent_by: admin)
        event_item = create(:ledger_item)
        card_grant_item = create(:ledger_item)
        unmapped_item = create(:ledger_item)
        Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: event_item, mapped_by: admin)
        Ledger::Mapping.map_primary!(ledger: card_grant.ledger, ledger_item: card_grant_item, mapped_by: admin)

        create_session(admin, verified: true)

        get :ledger_items, params: { unmapped: "0" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Ledger items spec event", "#{card_grant.email}&#39;s card grant")
        [event_item, card_grant_item, unmapped_item].each do |item|
          expect(response.body).to include(ledger_item_process_admin_path(item))
        end
      end
    end
  end

  describe "#ledger_item_process" do
    render_views

    it "renders the item, its current mapping and the mapper's suggestion" do
      admin = create(:user, :make_admin)
      event = create(:event, name: "Ledger item process spec event")
      # refresh! recomputes `memo` from the item's transactions, so the
      # searched-for text has to be a custom memo to survive being mapped.
      ledger_item = create(:ledger_item, custom_memo: "A transaction worth mapping")
      Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item:, mapped_by: admin)

      create_session(admin, verified: true)

      get :ledger_item_process, params: { id: ledger_item.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("A transaction worth mapping")
      expect(response.body).to include("Ledger item process spec event")
      expect(response.body).to include("What the mapper would do")

      combobox = Nokogiri::HTML(response.body).at_css("[data-combobox-url-value*='event_search']")
      expect(combobox["data-combobox-selected-value"]).to eq(event.id.to_s)
    end

    # The "Map to NoEvent" form beside the event picker also submits an
    # `event_id`, so the picker has to override the derived DOM id.
    it "does not emit a duplicate DOM id on the two event fields" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      get :ledger_item_process, params: { id: ledger_item.id }

      doc = Nokogiri::HTML(response.body)
      all_ids = doc.css("[id]").map { |el| el["id"] }.tally

      expect(doc.at_css("input[role=combobox]#set_event_id")).to be_present
      expect(all_ids.values_at("set_event_id", "event_id")).to all(be <= 1)
    end

    it "renders a card grant mapping, its history and its transactions" do
      admin = create(:user, :make_admin)
      create(:governance_admin_transfer_limit, user: admin)
      card_grant = create(:card_grant, sent_by: admin)
      canonical_transaction = create(:canonical_transaction, memo: "CARD GRANT SPEND")
      ledger_item = canonical_transaction.ledger_item
      Ledger::Mapping.map_primary!(ledger: card_grant.ledger, ledger_item:, mapped_by: admin)
      Ledger::Mapping.map_non_primary!(ledger: create(:ledger), ledger_item:, mapped_by: admin)

      create_session(admin, verified: true)

      get :ledger_item_process, params: { id: ledger_item.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("#{card_grant.email}&#39;s card grant")
      expect(response.body).to include("CARD GRANT SPEND")
      expect(response.body).to include("Mapping history")
      expect(response.body).to include("Other ledgers")

      # The preselected label has to match what card_grant_search returns, or
      # the field changes its text when the same grant is picked again.
      combobox = Nokogiri::HTML(response.body).at_css("[data-combobox-url-value*='card_grant_search']")
      expect(combobox["data-combobox-selected-value"]).to eq(card_grant.id.to_s)

      get :card_grant_search, params: { q: card_grant.email }, format: :json
      from_endpoint = JSON.parse(response.body).find { |o| o["value"] == card_grant.id.to_s }["label"]

      expect(combobox["data-combobox-label-value"]).to eq(from_endpoint)
    end

    it "renders an item's pending transactions" do
      admin = create(:user, :make_admin)
      canonical_pending_transaction = create(:canonical_pending_transaction, memo: "STILL IN FLIGHT")

      create_session(admin, verified: true)

      get :ledger_item_process, params: { id: canonical_pending_transaction.ledger_item.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("STILL IN FLIGHT")
    end

    it "renders an unmapped item" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item, custom_memo: "Nobody's transaction")

      create_session(admin, verified: true)

      get :ledger_item_process, params: { id: ledger_item.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Unmapped")
    end
  end

  describe "#ledger_item_set_ledger" do
    it "maps the item to an event's primary ledger" do
      admin = create(:user, :make_admin)
      event = create(:event)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      post :ledger_item_set_ledger, params: { id: ledger_item.id, target: "event", event_id: event.id }

      expect(response).to redirect_to(ledger_item_process_admin_path(ledger_item))
      expect(ledger_item.reload.primary_ledger).to eq(event.ledger)
      expect(ledger_item.primary_mapping.mapped_by).to eq(admin)
    end

    it "maps the item to a card grant's primary ledger" do
      admin = create(:user, :make_admin)
      create(:governance_admin_transfer_limit, user: admin)
      # An admin-sent grant skips the source event's balance check.
      card_grant = create(:card_grant, sent_by: admin)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      post :ledger_item_set_ledger, params: { id: ledger_item.id, target: "card_grant", card_grant_id: card_grant.id }

      expect(ledger_item.reload.primary_ledger).to eq(card_grant.ledger)
    end

    it "unmaps the item" do
      admin = create(:user, :make_admin)
      event = create(:event)
      ledger_item = create(:ledger_item)
      Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item:, mapped_by: admin)

      create_session(admin, verified: true)

      post :ledger_item_set_ledger, params: { id: ledger_item.id, target: "unmap" }

      expect(ledger_item.reload.primary_ledger).to be_nil
    end

    it "flashes an error when unmapping an already unmapped item" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      post :ledger_item_set_ledger, params: { id: ledger_item.id, target: "unmap" }

      expect(flash[:error]).to eq("This ledger item isn't mapped to a primary ledger.")
    end
  end

  describe "#ledger_item_run_mapper" do
    it "reports back when the mapper can't work out a ledger" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      post :ledger_item_run_mapper, params: { id: ledger_item.id }

      expect(flash[:error]).to eq("The mapper couldn't work out a ledger for this item.")
      expect(ledger_item.reload.primary_ledger).to be_nil
    end
  end

  describe "#ledger_item_refresh" do
    it "recomputes the item's cached columns" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item)
      ledger_item.update_columns(ct_count: 99)

      create_session(admin, verified: true)

      post :ledger_item_refresh, params: { id: ledger_item.id }

      expect(response).to redirect_to(ledger_item_process_admin_path(ledger_item))
      expect(ledger_item.reload.ct_count).to eq(0)
    end
  end

  describe "#ledger_items" do
    render_views

    it "links each item to its process page" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      get :ledger_items

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ledger_item_process_admin_path(ledger_item))
    end
  end

  describe "#card_grant_search" do
    it "returns matching card grants as combobox options" do
      admin = create(:user, :make_admin)
      create(:governance_admin_transfer_limit, user: admin)
      card_grant = create(:card_grant, sent_by: admin)

      create_session(admin, verified: true)

      get :card_grant_search, params: { q: card_grant.email }, format: :json

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to contain_exactly(
        "value" => card_grant.id.to_s,
        "label" => "#{card_grant.email} — #{card_grant.event.name}",
        "badge" => "ID: #{card_grant.id}"
      )
    end
  end

  describe "#ledger_item_update_memo" do
    it "sets and clears the custom memo" do
      admin = create(:user, :make_admin)
      ledger_item = create(:ledger_item)

      create_session(admin, verified: true)

      post :ledger_item_update_memo, params: { id: ledger_item.id, custom_memo: "Renamed by ops" }
      expect(ledger_item.reload.custom_memo).to eq("Renamed by ops")

      post :ledger_item_update_memo, params: { id: ledger_item.id, custom_memo: "" }
      expect(ledger_item.reload.custom_memo).to be_nil
    end
  end

  describe "#set_wise_transfer" do
    it "maps the canonical transaction's ledger item onto the transfer's event ledger" do
      admin = create(:user, :make_admin)
      event = create(:event)
      wise_transfer = WiseTransfer.create!(
        event:,
        user: admin,
        aasm_state: "sent",
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Fiona Hackworth",
        recipient_email: "fiona@example.com",
        payment_for: "Speaker fee",
        recipient_birthday: "01/15/1990",
        # Both are required once the transfer has been sent.
        wise_id: "1234567",
        wise_recipient_id: "0199a1f0-7c3a-4a0b-9b2e-6d1f8a3c5e47",
        # Set so the after_create hook skips generate_quote!, which would
        # otherwise reach for a live exchange rate.
        quoted_usd_amount_cents: 130_00,
        usd_amount_cents: 130_00
      )
      canonical_transaction = create(:canonical_transaction, amount_cents: -130_00)

      create_session(admin, verified: true)

      post :set_wise_transfer, params: { id: canonical_transaction.id, wise_transfer_id: wise_transfer.id }

      expect(wise_transfer.reload).to be_deposited
      expect(canonical_transaction.reload.event).to eq(event)
      expect(canonical_transaction.ledger_item.primary_ledger).to eq(event.ledger)
      expect(canonical_transaction.ledger_item.primary_mapping.mapped_by).to eq(admin)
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

    it "lists only admins when asked to, for point-of-contact pickers" do
      admin = create(:user, :make_admin, full_name: "Admin Person")
      create_session(admin, verified: true)
      create(:user, full_name: "Regular Person")

      get(:user_search, params: { q: "Person", admins: "true" }, format: :json)

      expect(JSON.parse(response.body).pluck("label")).to eq(["Admin Person"])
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

    describe "#ledger_items" do
      it "goes straight to the only ledger item found" do
        ledger_item = create(:ledger_item, custom_memo: "Singular quick memo")
        create(:ledger_item, custom_memo: "Some other memo")

        get :ledger_items, params: { q: "Singular quick memo", quick: "true" }

        expect(response).to redirect_to(ledger_item_path(ledger_item))
      end

      it "only counts what the filters show" do
        create(:ledger_item, :with_primary_ledger, custom_memo: "Quick mapped memo")
        unmapped = create(:ledger_item, custom_memo: "Quick unmapped memo")

        get :ledger_items, params: { q: "Quick", quick: "true" }

        expect(response).to redirect_to(ledger_item_path(unmapped))
      end

      it "shows the list when more than one ledger item is found" do
        create(:ledger_item, :with_primary_ledger, custom_memo: "Quick mapped memo")
        create(:ledger_item, custom_memo: "Quick unmapped memo")

        get :ledger_items, params: { q: "Quick", quick: "true", unmapped: "0" }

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
