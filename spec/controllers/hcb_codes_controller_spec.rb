# frozen_string_literal: true

require "rails_helper"

RSpec.describe HcbCodesController, type: :controller do
  include SessionSupport
  render_views

  describe "GET #attach_receipt" do
    it "links to the lost receipt form on the signed upload page" do
      cpt = create(:canonical_pending_transaction, amount_cents: -1234, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction))
      create(:canonical_pending_event_mapping, canonical_pending_transaction: cpt, event: create(:event))
      hcb_code = cpt.local_hcb_code

      secret = hcb_code.signed_id(purpose: :receipt_upload, expires_in: 1.day)
      get :attach_receipt, params: { id: hcb_code.hashid, s: secret }

      expect(response).to be_successful
      link = Nokogiri::HTML.fragment(response.body).at_css('a[href*="lost_receipt"]')
      expect(link["href"]).to include("s=#{secret}")
    end

    it "lets a signed-in user the policy refuses upload with the secret" do
      cpt = create(:canonical_pending_transaction, amount_cents: -1234, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction))
      create(:canonical_pending_event_mapping, canonical_pending_transaction: cpt, event: create(:event))
      hcb_code = cpt.local_hcb_code
      create_session(create(:user), verified: true)

      get :attach_receipt, params: { id: hcb_code.hashid, s: hcb_code.signed_id(purpose: :receipt_upload, expires_in: 1.day) }

      expect(response).to be_successful
      input = Nokogiri::HTML.fragment(response.body).at_css("input[type=file]")
      expect(input["disabled"]).to be_nil
    end

    it "keeps the secret in the referrer out of AppSignal's tags" do
      hcb_code = create(:canonical_pending_transaction).local_hcb_code
      secret = hcb_code.signed_id(purpose: :receipt_upload, expires_in: 1.day)
      allow(Appsignal).to receive(:active?).and_return(true)
      allow(Appsignal).to receive(:add_tags)
      allow(Appsignal).to receive(:tag_request)

      request.headers["Referer"] = attach_receipt_hcb_code_url(hcb_code, s: secret)
      get :attach_receipt, params: { id: hcb_code.hashid, s: secret }

      filtered = "#{attach_receipt_hcb_code_url(hcb_code)}?s=[FILTERED]"
      expect(Appsignal).to have_received(:add_tags).with(hash_including(referrer: filtered))
      expect(Appsignal).to have_received(:tag_request).with(hash_including(referrer: filtered))
    end
  end

  describe "GET #show" do
    let(:event) {
      event = create(:event)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      event
    }
    let(:ach_transfer) { create(:ach_transfer, event:) }
    let(:hcb_code) { ach_transfer.local_hcb_code }

    before { create_session(create(:user, :make_auditor), verified: true) }

    it "shows the Process button after the transfer can no longer be canceled" do
      ach_transfer.update_column(:aasm_state, "deposited")

      get :show, params: { id: hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).to include(%(action="#{ach_start_approval_admin_path(ach_transfer)}"))
      expect(response.body).not_to include("Cancel transfer")
    end

    it "renders a charge on a card grant for its grantee" do
      grantor = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      grantee = create(:user)
      card = create(:stripe_card, :with_stripe_id, event: grantor, stripe_cardholder: create(:stripe_cardholder, user: grantee))
      card_grant = create(:card_grant, event: grantor, user: grantee, stripe_card: card)
      charge = create(:canonical_pending_transaction, event: grantor, amount_cents: -1000, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card: card, stripe_merchant_category_code: "5462"))
      Ledger::Mapping.map_primary!(ledger: card_grant.ledger, ledger_item: charge.local_hcb_code.ledger_item, mapped_by: create(:user, :make_admin))
      create_session(grantee, verified: true)

      get :show, params: { id: charge.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).to include(charge.local_hcb_code.public_id)
      expect(response.body).to include("Bakeries (bakeries)")

      # The grant page's ledger rows open the charge in a popover.
      get :show, params: { id: charge.local_hcb_code.hashid, frame: true }

      expect(response).to be_successful
      expect(response.body).to include("Address check")
    end

    it "links each CPT to its own page" do
      cpt = hcb_code.canonical_pending_transactions.sole

      get :show, params: { id: hcb_code.hashid }

      expect(response.body).to include(%(href="#{canonical_pending_transaction_path(cpt)}">CPT #{cpt.id}</a>))
    end

    it "posts comments to the code's ledger item" do
      item_hcb_code = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code
      ledger_item = item_hcb_code.ledger_item

      get :show, params: { id: item_hcb_code.hashid }

      form = Nokogiri::HTML5(response.body).at_css("form[action='#{ledger_item_comments_path(ledger_item)}']")
      expect(form).to be_present
      expect(form.at_css("input[name='comment[commentable_type]']")["value"]).to eq("Ledger::Item")
      expect(form.at_css("input[name='comment[commentable_id]']")["value"]).to eq(ledger_item.id.to_s)
    end

    # Posting a comment in the popover reloads it, which is when the ledger row
    # behind it picks up the new comment count.
    it "updates the counts on the item's ledger row when shown in a popover" do
      item_hcb_code = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code
      target = "turbo-stream[action='replace'][targets='.badges_ledger_item_#{item_hcb_code.ledger_item.id}']"

      get :show, params: { id: item_hcb_code.hashid, frame: true }
      expect(Nokogiri::HTML5(response.body).at_css(target)).to be_present

      get :show, params: { id: item_hcb_code.hashid }
      expect(Nokogiri::HTML5(response.body).at_css(target)).to be_nil
    end

    context "for a Wise transfer whose pending transaction is not grouped under its HCB code" do
      let(:wise_transfer) do
        WiseTransfer.create!(
          event:,
          user: create(:user),
          amount_cents: 100_00,
          currency: "GBP",
          recipient_country: "GB",
          recipient_name: "Fiona Hackworth",
          recipient_email: "fiona@example.com",
          payment_for: "Speaker fee",
          recipient_birthday: "01/15/1990",
          # Set so the after_create hook skips generate_quote!, which would
          # otherwise reach for a live exchange rate.
          quoted_usd_amount_cents: 130_00
        )
      end
      let(:hcb_code) { wise_transfer.local_hcb_code }

      before do
        # Reproduces production rows where the CPT's hcb_code write failed, so
        # HcbCode#pt is nil even though the transfer and its CPT both exist.
        wise_transfer.canonical_pending_transaction.update_column(:hcb_code, nil)
      end

      it "renders and still warns that the USD amount may change" do
        get :show, params: { id: hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).to include("might change")
      end

      it "drops the warning once a canonical transaction has settled the transfer" do
        # Settle through the short code in the memo, the way the bank memo does
        # in production. Without it the factory CT gets the catch-all code
        # HCB-000-<ct.id>, which collides with the `event` let's factory CPT
        # (HCB-000-<cpt.id>) whenever the two ids happen to match. The CT then
        # joins that CPT's HCB code and ledger item, and assign_ledger_item
        # raises.
        create(:canonical_transaction, amount_cents: -130_00, memo: "HCB-#{hcb_code.short_code}")

        get :show, params: { id: hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include("might change")
      end
    end

    describe "repayment menu" do
      let(:event) { create(:event) }
      let_it_be(:user) { create(:user) }
      let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza") }
      let(:repay_link) { new_disbursement_path(event_id: event.slug, repaid_ledger_item_id: expense.ledger_item.hashid) }

      before do
        create(:organizer_position, event:, user:)
        create_session(user, verified: true)
      end

      it "links straight to a repayment transfer for a non-card expense" do
        get :show, params: { id: expense.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).to include("Repay from another organization")
        expect(response.body).to include(%(href="#{ERB::Util.html_escape(repay_link)}"))
        expect(response.body).not_to include("Pay back personally")
      end

      it "is hidden once the expense has been repaid" do
        disbursement = create(:disbursement, event:)
        disbursement.build_repayment(repaid_ledger_item: expense.ledger_item, amount_cents: 100_00).save!(validate: false)

        get :show, params: { id: expense.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include("Repay from another organization")
        expect(response.body).not_to include("Repay transaction")
      end

      it "is hidden for income" do
        income = create(:canonical_transaction, event:, amount_cents: 100_00)

        get :show, params: { id: income.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include("Repay from another organization")
        expect(response.body).not_to include("Repay transaction")
      end

      it "does not offer personal repayment when the user is not authorized on the primary ledger" do
        grant_event = create(:event, :with_positive_balance)
        create(:organizer_position, event: grant_event, user:, role: :manager)
        card_grant = create(:card_grant, event: grant_event)
        card_grant.stripe_card.update_columns(last4: "4242", event_id: grant_event.id)
        rpst = create(:raw_pending_stripe_transaction, stripe_card: card_grant.stripe_card, stripe_merchant_category_code: "5462")
        charge = create(:canonical_pending_transaction, event: grant_event, amount_cents: -15_00, raw_pending_stripe_transaction: rpst)
        charge_item = charge.local_hcb_code.ledger_item
        charge_item.ledger_mappings.where(on_primary_ledger: true).delete_all
        create(:ledger_mapping, :on_primary, ledger: card_grant.ledger, ledger_item: charge_item)

        get :show, params: { id: charge.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include("Pay back personally")
        expect(response.body).not_to include("Repay personally")
      end
    end

    context "marking a repayment" do
      render_views

      let(:event) { create(:event) }
      let_it_be(:user) { create(:user) }
      let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza") }
      let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Venmo from Sam") }

      before do
        create(:organizer_position, event:, user:)
        create_session(user, verified: true)
      end

      it "offers income a match with an expense of the same amount" do
        expense

        get :show, params: { id: income.local_hcb_code.hashid }

        expect(response.body).to include("Mark as a repayment")
        expect(response.body).to include(candidates_ledger_item_repayment_path(income.ledger_item))
      end

      it "offers an expense a match with income of the same amount inside the repay modal" do
        income

        get :show, params: { id: expense.local_hcb_code.hashid }

        expect(response.body).to include("Repay transaction")
        expect(response.body).to include("Link an existing repayment")
        expect(response.body).to include(candidates_ledger_item_repayment_path(expense.ledger_item))
      end

      it "is hidden when nothing has an amount that fits" do
        create(:canonical_transaction, event:, amount_cents: 150_00)

        get :show, params: { id: expense.local_hcb_code.hashid }

        expect(response.body).not_to include("Link an existing repayment")
        expect(response.body).not_to include("Mark as repaid")
      end

      it "is hidden once the expense has been repaid" do
        RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: user).run
        create(:canonical_transaction, event:, amount_cents: 100_00)

        get :show, params: { id: expense.local_hcb_code.hashid }

        expect(response.body).not_to include("Link an existing repayment")
        expect(response.body).not_to include("Mark as repaid")
      end

      context "on a transfer from another organization" do
        let(:sender) { create(:event, name: "Sender Org") }
        let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00, name: "Covering supplies") }
        let!(:transfer_income) do
          create(:canonical_transaction, event:, amount_cents: 150_00, hcb_code: transfer.incoming_hcb_code).tap do |ct|
            ct.ledger_item.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
          end
        end

        it "shows an explanatory modal when the user is only a member of one organization" do
          expense

          get :show, params: { id: transfer_income.local_hcb_code.hashid }

          expect(response).to be_successful
          expect(response.body).to include("Mark as a repayment")
          expect(response.body).to include("You need to be a member, manager or owner of both organizations")
          expect(response.body).to include("Sender Org")
          expect(response.body).not_to include("Which expenses did this transfer repay?")
        end

        it "shows the transfer picker when the user is a member of both organizations" do
          create(:organizer_position, event: sender, user:, role: :member)
          expense

          get :show, params: { id: transfer_income.local_hcb_code.hashid }

          expect(response).to be_successful
          expect(response.body).to include("Mark as a repayment")
          expect(response.body).to include("Which expenses did this transfer repay?")
        end

        it "hides Reverse HCB transfer and shows split links once the transfer has been split" do
          create(:organizer_position, event: sender, user:, role: :member)
          expense
          RepaymentService::Split.new(
            ledger_item: transfer_income.ledger_item.reload,
            amounts_by_hashid: { expense.ledger_item.reload.hashid => "100.00" },
            created_by: user
          ).run

          get :show, params: { id: transfer_income.local_hcb_code.hashid }

          expect(response).to be_successful
          expect(response.body).not_to include("Reverse HCB transfer")
          expect(response.body).to include("Split into")
          expect(response.body).to include("Repaying PIZZA")
          expect(response.body).to include("Remaining transfer")
          expect(response.body).to include("Reversing Covering supplies")
        end
      end
    end
  end

  describe "Reverse transfer button" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let_it_be(:ach_transfer) { create(:ach_transfer, event:, column_id: "acht_original", aasm_state: :deposited) }

    before { create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true) }

    it "is shown to an admin on a deposited transfer" do
      create_session(create(:user, :make_admin), verified: true)

      get :show, params: { id: ach_transfer.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).to include(%(action="#{reverse_ach_transfer_path(ach_transfer)}"))
      expect(response.body).to include("Duplicate of another transfer")
    end

    it "is hidden from an auditor" do
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: ach_transfer.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).not_to include(reverse_ach_transfer_path(ach_transfer))
    end

    it "is hidden while the transfer is in transit" do
      ach_transfer.update!(aasm_state: :in_transit)
      create_session(create(:user, :make_admin), verified: true)

      get :show, params: { id: ach_transfer.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).not_to include(reverse_ach_transfer_path(ach_transfer))
    end

    it "links to the reversal once one was sent" do
      ach_transfer.update!(reversal_column_id: "acht_reversal")
      create_session(create(:user, :make_admin), verified: true)

      get :show, params: { id: ach_transfer.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).not_to include(reverse_ach_transfer_path(ach_transfer))
      expect(response.body).to include("https://dashboard.column.com/app/transfers/edit/ach/acht_reversal")
      expect(response.body).to include("reversal sent to Column")
    end
  end

  describe "Process button" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let_it_be(:member) { create(:user).tap { |user| create(:organizer_position, user:, event:, role: :manager) } }

    shared_examples "a Process button for staff" do
      it "is shown to an auditor" do
        create_session(create(:user, :make_auditor), verified: true)

        get :show, params: { id: transfer.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).to include(%(action="#{process_path}"))
      end

      it "is shown to an admin" do
        create_session(create(:user, :make_admin), verified: true)

        get :show, params: { id: transfer.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).to include(%(action="#{process_path}"))
      end

      it "is hidden from an organization manager" do
        create_session(member, verified: true)

        get :show, params: { id: transfer.local_hcb_code.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include(process_path)
      end
    end

    context "on a wire" do
      let_it_be(:transfer) do
        stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
          .to_return_json(status: 200, body: { country_code: "DE" })
        create(:wire, :pending, event:, user: member)
      end
      let(:process_path) { wire_process_admin_path(transfer) }

      it_behaves_like "a Process button for staff"
    end

    context "on a PayPal transfer" do
      let_it_be(:transfer) do
        # New PayPal transfers are refused at validation, so save past it to
        # stand in for one created before that.
        PaypalTransfer.new(
          event:,
          user: member,
          amount_cents: 25_00,
          memo: "Stickers",
          payment_for: "Stickers",
          recipient_name: "Orpheus",
          recipient_email: "orpheus@example.com"
        ).tap { |paypal_transfer| paypal_transfer.save!(validate: false) }
      end
      let(:process_path) { paypal_transfer_process_admin_path(transfer) }

      it_behaves_like "a Process button for staff"
    end
  end

  describe "wire tracking link" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let_it_be(:member) { create(:user).tap { |user| create(:organizer_position, user:, event:, role: :reader) } }
    let_it_be(:wire) do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      create(:wire, :approved, event:, user: member, column_id: "iwire_123")
    end

    # Saving the shared wire looks its bank's country up again.
    before do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
    end

    it "lets organizers copy a link that opens the tracking page" do
      create_session(member, verified: true)

      get :show, params: { id: wire.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).to include("Tracking link")
      link = Nokogiri::HTML(response.body).at_css("[data-clipboard-text-value*='/track?s=']")["data-clipboard-text-value"]
      expect(Wire.find_signed(Rack::Utils.parse_query(URI(link).query)["s"], purpose: :tracking)).to eq(wire)
    end

    it "is hidden until the wire is sent" do
      wire.update!(aasm_state: "pending", column_id: nil)
      create_session(member, verified: true)

      get :show, params: { id: wire.local_hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).not_to include("Tracking link")
    end
  end

  describe "GET #edit" do
    let(:event) { create(:event) }
    let(:other_event) { create(:event) }
    let(:user) { create(:user) }

    def create_transaction(event:, **)
      ct = create(:canonical_transaction, amount_cents: -1234, memo: "Test transaction", date: Date.current, **)
      create(:canonical_event_mapping, event:, canonical_transaction: ct)
      ct
    end

    # A transaction on both orgs, whose HcbCode#event is `event`
    def create_shared_transaction
      hcb_code = create_transaction(event:).reload.local_hcb_code
      create_transaction(event: other_event).update_column(:hcb_code, hcb_code.hcb_code) # after mapping, which writes the code
      hcb_code.update_column(:event_id, event.id)

      shared = HcbCode.find(hcb_code.id)
      expect(shared.event).to eq(event)
      expect(shared.events).to contain_exactly(event, other_event)
      shared
    end

    before do
      # Only who sees suggestions is under test, not how they're ranked
      stub_const("HcbCodeService::SuggestedMemos", Class.new(HcbCodeService::SuggestedMemos) do
        def initialize(**) = super(**, confidence: 0)
      end)
      create_transaction(event:, custom_memo: "Private memo")
      create_session(user, verified: true)
    end

    it "suggests memos from the org's other transactions to its members" do
      create(:organizer_position, user:, event:, role: :member)

      get :edit, params: { id: create_shared_transaction.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<option>Private memo</option>")
    end

    it "doesn't suggest them to someone who's only on another of the transaction's orgs" do
      create(:organizer_position, user:, event: other_event, role: :member)
      hcb_code = create_shared_transaction
      Receipt.insert!({ receiptable_type: "Ledger::Item", receiptable_id: hcb_code.ledger_item.id, suggested_memo: "Memo from the receipt", created_at: Time.current, updated_at: Time.current }) # skips needing a file

      get :edit, params: { id: hcb_code.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Private memo")
      expect(response.body).to include("<option>Memo from the receipt</option>")
    end

    it "lists only the suggestions in the datalist" do
      create(:organizer_position, user:, event:, role: :member)

      get :edit, params: { id: create_shared_transaction.id }

      datalist = Nokogiri::HTML5(response.body).at_css("datalist")
      expect(datalist.css("option").map(&:text)).to eq(["Private memo"])
      expect(datalist.text.strip).to eq("Private memo")
    end

    it "renders one rename form, wired to one datalist, in the heading's frame" do
      create(:organizer_position, user:, event:, role: :member)
      hcb_code = create_shared_transaction

      request.headers["Turbo-Frame"] = ActionView::RecordIdentifier.dom_id(hcb_code)
      get :edit, params: { id: hcb_code.id }

      doc = Nokogiri::HTML5(response.body)
      input = doc.css("input[name='hcb_code[memo]']").sole
      datalist = doc.css("datalist").sole
      expect(input.ancestors("turbo-frame")).to be_present
      expect(input["list"]).to eq(datalist["id"])
      expect(datalist.text.strip).to eq("Private memo")
      expect(doc.css("[id]").map { |el| el["id"] }.tally.select { |_, n| n > 1 }).to be_empty
    end
  end

  describe "GET #dispute" do
    let_it_be(:event) { create(:event) }
    let_it_be(:member) { create(:user) }

    before do
      create(:organizer_position, event:, user: member, role: :member)
      create_session(member, verified: true)
    end

    it "sends a disputable transaction to the dispute form with its code" do
      hcb_code = create(:canonical_transaction, event:, amount_cents: -500, date: 10.days.ago).local_hcb_code

      get :dispute, params: { id: hcb_code.hashid }

      expect(response).to redirect_to(a_string_starting_with("https://forms.hackclub.com/"))
      expect(response.location).to include("prefill_Transaction+Code=#{CGI.escape(hcb_code.hashid)}")
    end

    it "explains why a transaction can't be disputed" do
      hcb_code = create(:canonical_transaction, event:, amount_cents: -500, date: 91.days.ago).local_hcb_code

      get :dispute, params: { id: hcb_code.hashid }

      expect(response).to redirect_to(hcb_code_path(hcb_code))
      expect(flash[:error]).to eq("Bank account transactions older than 90 days can not be disputed.")
    end
  end

  describe "the count of comments on the other side of a transfer" do
    let(:sender) { create(:event, name: "Sender Org") }
    let(:recipient) { create(:event, name: "Recipient Org") }
    let(:transfer) { create(:disbursement, :deposited, source_event: sender, event: recipient, amount: 150_00) }
    let!(:outgoing) { transfer_item(sender, -150_00, transfer.outgoing_hcb_code, "Disbursement::Outgoing") }
    let!(:incoming) { transfer_item(recipient, 150_00, transfer.incoming_hcb_code, "Disbursement::Incoming") }
    let(:member) { create(:user) }

    before do
      [sender, recipient].each { |org| create(:organizer_position, event: org, user: member, role: :member) }
      create(:comment, commentable: incoming, admin_only: true)
    end

    def transfer_item(org, amount_cents, hcb_code, linked_object_type)
      ct = create(:canonical_transaction, event: org, amount_cents:)
      item = ct.ledger_item
      # The transaction gets an HCB code of its own on create, so move it to the transfer's
      item.hcb_code.update!(ledger_item: nil)
      ct.update_columns(hcb_code:)
      HcbCode.find_or_create_by!(hcb_code:).update!(ledger_item: item)
      item.update_columns(linked_object_type:, linked_object_id: transfer.id)
      item.reload
    end

    it "is hidden from a member when every comment is admin-only" do
      create_session(member, verified: true)

      get :show, params: { id: outgoing.hcb_code.hashid }

      expect(response).to be_successful
      expect(response.body).not_to match(/other comments? from/)
    end

    it "leaves admin-only comments out for a member" do
      create(:comment, commentable: incoming)
      create_session(member, verified: true)

      get :show, params: { id: outgoing.hcb_code.hashid }

      expect(response.body).to match(/View 1 other comment\s+from Recipient Org/)
    end

    it "includes admin-only comments for an auditor" do
      create(:comment, commentable: incoming)
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: outgoing.hcb_code.hashid }

      expect(response.body).to match(/View 2 other comments\s+from Recipient Org/)
    end
  end
end
