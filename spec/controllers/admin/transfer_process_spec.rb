# frozen_string_literal: true

require "rails_helper"

# The admin transfer tables open these screens in the shared popover, which
# fetches them as a turbo frame. Each one must render both ways.
#
# Only ACH transfers and disbursements have factories, so the rest are built
# here with `save!(validate: false)` — enough of a record to render the view,
# without reimplementing each model's full validation surface.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:event) { create(:event, :with_positive_balance) }
  let_it_be(:user) { create(:user) }

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  def build_transfer(kind)
    record =
      case kind
      when :ach_transfer then create(:ach_transfer, event:)
      when :disbursement then create(:disbursement)
      when :canonical_transaction then create(:canonical_transaction, transaction_source: create(:raw_csv_transaction))
      when :g_suite then create(:g_suite)
      when :wire then Wire.new(**common_attrs, **address_attrs, currency: "USD", bic_code: "HIBKUS44", account_number: "111111111", memo: "Venue")
      when :paypal_transfer then PaypalTransfer.new(**common_attrs, memo: "Venue")
      when :increase_check then IncreaseCheck.new(event:, user:, amount: 5_500, recipient_name: "Orpheus", recipient_email: "payee@example.com", memo: "Venue", payment_for: "Venue deposit", address_line1: "24 New Hampshire", address_city: "Irvine", address_state: "CA", address_zip: "92602")
      when :wise_transfer
        # Creating one for real fetches a live quote from Wise.
        allow_any_instance_of(WiseTransfer).to receive(:generate_quote!)
        WiseTransfer.new(**common_attrs, **address_attrs, currency: "USD", quoted_usd_amount_cents: 5_500)
      end

    unless record.persisted?
      record.run_callbacks(:validation) { true } # fills in columns such as ledger_id, without the validators
      record.save!(validate: false)
    end
    record
  end

  def common_attrs
    { event:, user:, amount_cents: 5_500, recipient_name: "Orpheus", recipient_email: "payee@example.com", payment_for: "Venue deposit" }
  end

  def address_attrs
    { address_line1: "24 New Hampshire", address_city: "Irvine", address_state: "CA", address_postal_code: "92602", recipient_country: "US" }
  end

  # The index each screen's back link returns to; transactions and Google
  # Workspaces never had one.
  back_paths = {
    ach_start_approval: :ach_admin_index_path,
    disbursement_process: :disbursements_admin_index_path,
    wire_process: :wires_admin_index_path,
    wise_transfer_process: :wise_transfers_admin_index_path,
    paypal_transfer_process: :paypal_transfers_admin_index_path,
    increase_check_process: :increase_checks_admin_index_path,
  }.freeze

  {
    ach_start_approval: :ach_transfer,
    disbursement_process: :disbursement,
    wire_process: :wire,
    wise_transfer_process: :wise_transfer,
    paypal_transfer_process: :paypal_transfer,
    increase_check_process: :increase_check,
    transaction: :canonical_transaction,
    google_workspace_process: :g_suite,
  }.each do |action, kind|
    context "##{action}" do
      it "renders standalone, with the layout" do
        transfer = build_transfer(kind)

        get action, params: { id: transfer.id }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("HCB Admin")
      end

      it "renders as the popover's frame, without the layout" do
        transfer = build_transfer(kind)
        frame_id = "#{transfer.class.name.underscore}_process_#{transfer.id}"
        request.headers["Turbo-Frame"] = frame_id

        get action, params: { id: transfer.id }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(%(id="#{frame_id}"))
        expect(response.body).not_to include("HCB Admin")
        expect(response.body).not_to include("Back to ")
      end

      if back_paths.key?(action)
        it "links back to its table above the title when standalone" do
          transfer = build_transfer(kind)

          get action, params: { id: transfer.id }

          back = Nokogiri::HTML(response.body).css("a").find { |a| a.text.include?("Back to") }
          expect(back&.[]("href")).to eq(send(back_paths[action]))
          expect(response.body.index("Back to")).to be < response.body.index("<h2")
        end
      end

      # A form that submits inside the popover's frame gets a redirect with no
      # matching frame, and the popover shows "Content missing".
      it "submits every non-GET form out of the popover's frame" do
        transfer = build_transfer(kind)
        request.headers["Turbo-Frame"] = "#{transfer.class.name.underscore}_process_#{transfer.id}"

        get action, params: { id: transfer.id }

        trapped = Nokogiri::HTML(response.body).css("form").reject do |form|
          form["method"].to_s.downcase == "get" ||
            form["data-controller"] == "form" || # answered with a turbo stream
            form["data-turbo-frame"] == "_top" ||
            form.css("[type=submit], button:not([type=button])").all? { |submitter| submitter["data-turbo-frame"] == "_top" }
        end

        expect(trapped.map { |form| form["action"] }).to be_empty
      end
    end
  end

  describe "the small wire fee checkbox" do
    before do
      stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "GB" })
    end

    def fee_checkbox
      Nokogiri::HTML(response.body).at_css("input[type=checkbox][name=charge_fee]")
    end

    [true, false].each do |sidebar|
      context sidebar ? "with the sidebar flag" : "without the sidebar flag" do
        before { Flipper.disable(Admin::SidebarLayout::FLAG) unless sidebar }

        it "is ticked for a payment's wire under the minimum" do
          wire = build_transfer(:wire)
          create(:payment_attempt, :wire, payment: create(:payment, payee: create(:payee, event:)), payout: wire)

          get :wire_process, params: { id: wire.id }

          expect(fee_checkbox["checked"]).to be_present
        end

        it "is unticked for a payment's wire when the organization is exempt" do
          Flipper.enable(:exempt_from_wire_minimum, event)
          wire = build_transfer(:wire)
          create(:payment_attempt, :wire, payment: create(:payment, payee: create(:payee, event:)), payout: wire)

          get :wire_process, params: { id: wire.id }

          expect(fee_checkbox["checked"]).to be_nil
        end

        it "is unticked for a wire that isn't for a payment" do
          get :wire_process, params: { id: build_transfer(:wire).id }

          expect(fee_checkbox["checked"]).to be_nil
        end
      end
    end
  end

  describe "the recipient's legal entity type" do
    # Herb embeds every branch of a page's conditionals in an inert template.
    def visible_text
      document = Nokogiri::HTML(response.body)
      document.css("template, script").remove
      document.text.squish
    end

    before do
      stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "GB" })
    end

    {
      ach_start_approval: [:ach_transfer, :ach],
      increase_check_process: [:increase_check, :check],
      wire_process: [:wire, :wire],
      wise_transfer_process: [:wise_transfer, :wise],
    }.each do |action, (kind, payout_method)|
      [true, false].each do |sidebar|
        context "##{action} #{sidebar ? "with" : "without"} the sidebar flag" do
          before { Flipper.disable(Admin::SidebarLayout::FLAG) unless sidebar }

          it "is shown when the transfer pays out a payment" do
            transfer = build_transfer(kind)
            payee = create(:payee, event:, legal_entity: create(:legal_entity, entity_type: :corporation))
            create(:payment_attempt, payout_method, payment: create(:payment, payee:), payout: transfer)

            get action, params: { id: transfer.id }

            expect(response).to have_http_status(:ok)
            expect(visible_text).to match(/Entity type:? Corporation/)
          end

          it "is left out for other transfers" do
            transfer = build_transfer(kind)

            get action, params: { id: transfer.id }

            expect(response).to have_http_status(:ok)
            expect(visible_text).not_to include("Entity type")
          end
        end
      end
    end
  end

  # `data-turbo-method` links only POST if Turbo intercepts the click; a plain
  # GET on this path has no matching route, so it must be a real form.
  it "toggles ACH speed with a POST form, not a link" do
    transfer = build_transfer(:ach_transfer)

    get :ach_start_approval, params: { id: transfer.id }

    expect(response.body).to include(%(action="#{toggle_speed_ach_transfer_path(transfer)}"))
    expect(response.body).not_to include(%(data-turbo-method="post"))
  end

  it "opens the ACH review in the popover from the transfers table" do
    transfer = build_transfer(:ach_transfer)

    get :ach

    expect(response.body).to include(%(data-modal="shared_popover"))
    expect(response.body).to include(%(data-popover-frame-id="ach_transfer_process_#{transfer.id}"))
  end

  it "opens a disbursement in the popover from its row's view icon once it's past review" do
    disbursement = build_transfer(:disbursement)
    disbursement.update_columns(aasm_state: "pending")

    get :disbursements

    expect(response.body).to include(%(data-popover-frame-id="disbursement_process_#{disbursement.id}"))
  end

  it "opens a Google Workspace in the popover from the table" do
    g_suite = build_transfer(:g_suite)

    get :google_workspaces

    expect(response.body).to include(%(data-popover-frame-id="g_suite_process_#{g_suite.id}"))
  end

  # Reviewing from a table's popover posts with the table as the referrer, so
  # the admin lands back on the queue rather than on the full review page.
  describe "after approving" do
    let(:disbursement) { build_transfer(:disbursement) }

    before do
      allow_any_instance_of(described_class).to receive(:enforce_sudo_mode).and_return(true)
      allow_any_instance_of(Disbursement).to receive(:approve_by_admin)
    end

    it "returns to the table it was reviewed from" do
      request.env["HTTP_REFERER"] = "http://test.host#{disbursements_admin_index_path}"

      post :disbursement_approve, params: { id: disbursement.id }

      expect(response).to redirect_to(disbursements_admin_index_path)
    end

    it "falls back to the review page" do
      post :disbursement_approve, params: { id: disbursement.id }

      expect(response).to redirect_to(disbursement_process_admin_path(disbursement))
    end

    it "always goes to the review page without the sidebar flag" do
      Flipper.disable(Admin::SidebarLayout::FLAG)
      request.env["HTTP_REFERER"] = "http://test.host#{disbursements_admin_index_path}"

      post :disbursement_approve, params: { id: disbursement.id }

      expect(response).to redirect_to(disbursement_process_admin_path(disbursement))
    end
  end

  describe "process screens without the sidebar flag" do
    before { Flipper.disable(Admin::SidebarLayout::FLAG) }

    it "keep the full admin layout, even for a frame request" do
      disbursement = build_transfer(:disbursement)
      request.headers["Turbo-Frame"] = "disbursement_process_#{disbursement.id}"

      get :disbursement_process, params: { id: disbursement.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("HCB Admin")
    end
  end
end
