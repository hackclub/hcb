# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::ItemsController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:event) { create(:event) }
  let(:ledger) { event.ledger }
  let_it_be(:item) { create(:ledger_item) }

  before do
    create(:ledger_mapping, :on_primary, ledger:, ledger_item: item)
  end

  context "as a member" do
    let_it_be(:member_user) { create(:user) }

    before_all do
      create(:organizer_position, event:, user: member_user, role: :member)
    end

    before do
      create_session(member_user, verified: true)
    end

    describe "PATCH #rename" do
      it "updates the memo and responds with a turbo stream" do
        patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "New memo" } }

        expect(response).to be_successful
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
        expect(item.reload.memo).to eq("New memo")
        expect(response.body).to include("New memo")
        expect(response.body).to include("turbo-stream")
      end

      context "with an AI memo suggestion from a receipt" do
        let(:ai_memo_stream) { "turbo-stream[action='replace'][target='#{ActionView::RecordIdentifier.dom_id(item, :ai_memo)}']" }

        before do
          Receipt.create!(receiptable: item, user: create(:user), upload_method: :api, suggested_memo: "☕ Coffee from Cafe",
                          file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })
        end

        it "marks the memo custom and withdraws the suggestion" do
          patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "New memo" } }

          expect(response.body).to include(%(data-custom-memo="true">New memo</span>))
          ai_memo = Nokogiri::HTML5(response.body).at_css(ai_memo_stream)
          expect(ai_memo).to be_present
          expect(ai_memo.to_html).not_to include("data-memo-suggestion-param")
        end

        it "offers the suggestion again when the memo is cleared" do
          item.update_custom_memo!("Old memo")

          patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "" } }

          expect(item.reload.custom_memo).to be_nil
          expect(response.body).to include(%(data-custom-memo="false"))
          ai_memo = Nokogiri::HTML5(response.body).at_css(ai_memo_stream)
          expect(ai_memo.to_html).to include(%(data-memo-suggestion-param="☕ Coffee from Cafe"))
        end
      end
    end

    describe "POST #toggle_tag" do
      let(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }

      it "adds the tag and then removes it on a second toggle" do
        post :toggle_tag, params: { item_id: item.hashid, tag_id: tag.hashid }
        expect(item.reload.tags).to include(tag)

        post :toggle_tag, params: { item_id: item.hashid, tag_id: tag.hashid }
        expect(item.reload.tags).not_to include(tag)
      end

      it "refuses a tag from another organization" do
        other_event = create(:event)
        create(:organizer_position, user: member_user, event: other_event, role: :member)
        other_tag = other_event.tags.create!(label: "Other", emoji: "🎉", color: "red")

        post :toggle_tag, params: { item_id: item.hashid, tag_id: other_tag.hashid }

        expect(item.reload.tags).to be_empty
      end

      it "does not accept a tag's integer id" do
        expect {
          post :toggle_tag, params: { item_id: item.hashid, tag_id: tag.id }
        }.to raise_error(ActiveRecord::RecordNotFound)

        expect(item.reload.tags).to be_empty
      end
    end

    describe "GET #tag_menu" do
      let(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }
      let(:delete_button) { %(action="#{event_tag_path(event, tag)}") }

      it "lists the event's tags to toggle, each with a delete button, then a divider and the Create tag link" do
        tag

        get :tag_menu, params: { item_id: item.hashid, create_tag: "true" }

        expect(response).to be_successful
        expect(response.body).to include(ledger_item_toggle_tag_path(item))
        expect(response.body).to include(delete_button)
        expect(response.body).to include("tags__divider")
        expect(response.body).to include("Create tag")
      end

      it "offers the Create tag link alone, with no divider, when the org has no tags yet" do
        get :tag_menu, params: { item_id: item.hashid, create_tag: "true" }

        expect(response.body).to include("Create tag")
        expect(response.body).not_to include("tags__divider")
      end

      it "offers the org's tags without a Create tag link or its divider off the org's pages" do
        tag

        get :tag_menu, params: { item_id: item.hashid, create_tag: "false" }

        expect(response.body).to include(ledger_item_toggle_tag_path(item))
        expect(response.body).not_to include("Create tag")
        expect(response.body).not_to include("tags__divider")
      end
    end

    describe "GET #dispute" do
      it "sends a disputable transaction to the dispute form with a link to the item" do
        create(:canonical_transaction, amount_cents: -500, date: 10.days.ago, ledger_item_id: item.id)

        get :dispute, params: { item_id: item.hashid }

        expect(response).to redirect_to(a_string_starting_with("https://forms.hackclub.com/"))
        expect(response.location).to include(CGI.escape(ledger_item_url(item)))
        expect(response.location).not_to include("HcbCode")
      end

      it "explains why a transaction can't be disputed" do
        get :dispute, params: { item_id: item.hashid }

        expect(response).to redirect_to(ledger_item_path(item))
        expect(flash[:error]).to eq("This is not a valid transaction")
      end
    end

    describe "POST #invoice_as_personal_transaction" do
      before { create(:hcb_code, ledger_item: item) }

      it "reports why the invoice couldn't be created rather than claiming one exists" do
        post :invoice_as_personal_transaction, params: { item_id: item.hashid }

        expect(flash[:error]).to include("Invoices can only be generated for card charges.")
        expect(response).to redirect_to(hcb_code_path(item.hcb_code))
        expect(PersonalTransaction.where(ledger_item: item)).not_to exist
      end

      context "when a repayment invoice already exists" do
        it "redirects to the existing invoice" do
          allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
          # Validations are skipped so this stands in for any already-invoiced
          # item; the branch under test only cares that a row is persisted.
          existing = PersonalTransaction.new(ledger_item: item, reporter: member_user, invoice: create(:invoice))
          existing.save!(validate: false)

          post :invoice_as_personal_transaction, params: { item_id: item.hashid }

          expect(flash[:error]).to eq("A repayment invoice already exists for this transaction.")
          expect(response).to redirect_to(invoice_path(existing.invoice))
          expect(PersonalTransaction.where(ledger_item: item).count).to eq(1)
        end
      end
    end
  end

  describe "GET #show" do
    context "when the item has no HCB code" do
      it "renders for an auditor" do
        create_session(create(:user, :make_auditor), verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        expect(response.body).to include(item.memo)
      end

      it "lists the item's receipts for an auditor" do
        create_session(create(:user, :make_auditor), verified: true)
        receipt = Receipt.new(receiptable: item, user: create(:user), upload_method: :api)
        receipt.file.attach(io: File.open(file_fixture("receipt.png")), filename: "receipt.png", content_type: "image/png")
        receipt.save!

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        expect(response.parsed_body.at_css("#receipt_#{receipt.id}")).to be_present
      end

      it "renders for a member" do
        create(:organizer_position, event:, user: (user = create(:user)), role: :member)
        create_session(user, verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        expect(response.body).to include(item.memo)
      end

      it "is not authorized for a user outside the event" do
        create_session(create(:user), verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to include("not authorized")
      end
    end

    context "for a card charge" do
      it "offers the transaction's actions through ledger item routes" do
        create_session(create(:user, :make_admin), verified: true)
        stripe_card = create(:stripe_card, :with_stripe_id, event:)
        charge = create(:canonical_pending_transaction, event:, amount_cents: -1000, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:, stripe_merchant_category_code: "5462"))
        charge_item = charge.local_hcb_code.ledger_item

        get :show, params: { id: charge_item.hashid }

        expect(response).to be_successful
        expect(response.body).to include("Dispute this transaction")
        expect(response.body).to include(ledger_item_dispute_path(charge_item))
        expect(response.body).to include("Repay transaction")
        expect(response.body).to include("Pay back personally")
        expect(response.body).to include("Transfer from another organization")
        expect(response.body).to include(ledger_item_invoice_as_personal_transaction_path(charge_item))
        expect(response.body).not_to include("Flag as personal transaction")
        expect(response.body).not_to include(dispute_hcb_code_path(charge.local_hcb_code))
      end

      it "does not offer personal repayment for card charges under $1" do
        create_session(create(:user, :make_admin), verified: true)
        stripe_card = create(:stripe_card, :with_stripe_id, event:)
        charge = create(:canonical_pending_transaction, event:, amount_cents: -50, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:, stripe_merchant_category_code: "5462"))
        charge_item = charge.local_hcb_code.ledger_item

        get :show, params: { id: charge_item.hashid }

        expect(response).to be_successful
        expect(response.body).to include("Repay from another organization")
        expect(response.body).not_to include("Pay back personally")
      end

      it "includes linking an existing repayment in the repay modal when a matching deposit exists" do
        create_session(create(:user, :make_admin), verified: true)
        stripe_card = create(:stripe_card, :with_stripe_id, event:)
        charge = create(:canonical_pending_transaction, event:, amount_cents: -1000, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:, stripe_merchant_category_code: "5462"))
        charge_item = charge.local_hcb_code.ledger_item
        create(:canonical_transaction, event:, amount_cents: 1000, memo: "Venmo repayment")

        get :show, params: { id: charge_item.hashid }

        expect(response).to be_successful
        expect(response.body).to include("Repay transaction")
        expect(response.body).to include("Pay back personally")
        expect(response.body).to include("Transfer from another organization")
        expect(response.body).to include("Link an existing repayment")
        expect(response.body).not_to include("Mark as repaid")
      end

      it "hides personal repayment for a partially repaid card charge" do
        create_session(create(:user, :make_admin), verified: true)
        stripe_card = create(:stripe_card, :with_stripe_id, event:)
        charge = create(:canonical_pending_transaction, event:, amount_cents: -100_00, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:, stripe_merchant_category_code: "5462"))
        charge_item = charge.local_hcb_code.ledger_item
        disbursement = create(:disbursement, event:)
        disbursement.build_repayment(repaid_ledger_item: charge_item, amount_cents: 40_00).save!(validate: false)

        get :show, params: { id: charge_item.hashid }

        expect(response).to be_successful
        expect(response.body).to include("Repay from another organization")
        expect(response.body).not_to include("Pay back personally")
      end

      it "hides all repayment actions for a fully repaid card charge" do
        create_session(create(:user, :make_admin), verified: true)
        stripe_card = create(:stripe_card, :with_stripe_id, event:)
        charge = create(:canonical_pending_transaction, event:, amount_cents: -100_00, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:, stripe_merchant_category_code: "5462"))
        charge_item = charge.local_hcb_code.ledger_item
        disbursement = create(:disbursement, event:)
        disbursement.build_repayment(repaid_ledger_item: charge_item, amount_cents: 100_00).save!(validate: false)

        get :show, params: { id: charge_item.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include("Repay transaction")
        expect(response.body).not_to include("Repay from another organization")
        expect(response.body).not_to include("Repay personally")
        expect(response.body).not_to include("Pay back personally")
      end

      it "hides personal repayment for a declined card charge" do
        create_session(create(:user, :make_admin), verified: true)
        stripe_card = create(:stripe_card, :with_stripe_id, event:)
        charge = create(:canonical_pending_transaction, event:, amount_cents: -1000, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:, stripe_merchant_category_code: "5462"))
        charge_item = charge.local_hcb_code.ledger_item
        charge_item.update!(status: :declined)

        get :show, params: { id: charge_item.hashid }

        expect(response).to be_successful
        expect(response.body).not_to include("Pay back personally")
        expect(response.body).not_to include("Repay personally")
      end

      it "shows a grant card charge's merchant and card to a manager of the grant's organization" do
        grant_event = create(:event, :with_positive_balance)
        create(:organizer_position, event: grant_event, user: (manager = create(:user)), role: :manager)
        create_session(manager, verified: true)
        card_grant = create(:card_grant, event: grant_event)
        card_grant.stripe_card.update_columns(last4: "4242", event_id: grant_event.id) # production issues grant cards on the grant's organization
        charge_item = create(:ledger_item, linked_object: create(:raw_pending_stripe_transaction, stripe_card: card_grant.stripe_card, stripe_merchant_category_code: "5462").card_charge)
        create(:ledger_mapping, :on_primary, ledger: card_grant.ledger, ledger_item: charge_item)

        get :show, params: { id: charge_item.hashid, frame: true }

        expect(response).to be_successful
        expect(response.body).not_to include("Sign in to view")
        expect(response.body).to include("4242")
        expect(response.body).not_to include("XXXX")
      end
    end

    context "when asked to reverse a receipt pairing" do
      let(:receipt) do
        Receipt.create!(receiptable: item, user: create(:user), upload_method: :email_receipt_bin,
                        file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })
      end

      before { create(:hcb_code, code_type: ::TransactionGroupingEngine::Calculate::HcbCode::UNKNOWN_CODE, ledger_item: item) }

      it "asks a member to confirm the reversal" do
        create(:organizer_position, event:, user: (user = create(:user)))
        create_session(user, verified: true)

        get :show, params: { id: item.hashid, reverse: receipt.id }

        expect(response).to be_successful
        modal = Nokogiri::HTML5(response.body).at_css("#reverse_receipt_modal")
        expect(modal.text).to include("Reverse receipt pairing")
        expect(modal.at_css("form")["action"]).to eq(reverse_receipt_path(receipt.id, format: :html))
        expect(modal.ancestors("turbo-frame")).to be_empty
      end
    end

    describe "tags" do
      let(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }

      before { item.tags << tag }

      it "shows the item's tags to an auditor who can't change them" do
        create_session(create(:user, :make_auditor), verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        expect(response.body).to include("Snacks")
        expect(response.parsed_body.at_css(".ledger_item_#{item.hashid}_tag_#{tag.hashid}")).to be_present
        expect(response.body).not_to include("+ Add tag")
      end

      it "offers the add-tag menu to an admin" do
        create_session(create(:user, :make_admin), verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        expect(response.body).to include("+ Add tag")
        expect(response.body).to include(ledger_item_toggle_tag_path(item))
      end

      it "offers tag deletion to a member who may delete the tag" do
        create(:organizer_position, event:, user: (member = create(:user, :make_auditor)), role: :member)
        create_session(member, verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        expect(response.body).to include(%(action="#{event_tag_path(event, tag)}"))
      end

      it "renders the row on a linked object with no details list of its own" do
        hcb_event = create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)
        allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
        group = create(:fee_reimbursement_group, key: "2026_42")
        hcb_tag = hcb_event.tags.create!(label: "Fees", emoji: "🏦", color: "muted")
        group.ledger_item.tags << hcb_tag
        create_session(create(:user, :make_auditor), verified: true)

        get :show, params: { id: group.ledger_item.hashid }

        expect(response).to be_successful
        expect(response.parsed_body.at_css(".ledger_item_#{group.ledger_item.hashid}_tag_#{hcb_tag.hashid}")).to be_present
      end
    end

    describe "the donor edit modal on a donation" do
      let(:recurring_donation) do
        RecurringDonation.create!(event:, name: "Jane Smith", email: "jane@example.com", amount: 10_00, anonymous: true,
                                  stripe_subscription_id: "sub_test", stripe_customer_id: "cus_test", stripe_status: "active")
      end
      let(:donation) { create(:donation, event:, recurring_donation:, anonymous: false, aasm_state: :deposited) }
      let(:item) { create(:ledger_item, linked_object: donation) }

      it "pre-checks anonymous from the recurring donation and warns that edits apply to the whole series" do
        create_session(create(:user, :make_admin), verified: true)

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        modal = Nokogiri::HTML5(response.body).at_css("#update_donation_#{donation.hashid}")
        expect(modal.at_css("input[name='donation[anonymous]'][type='checkbox']")["checked"]).to be_present
        expect(modal.text).to include("Updating the donor's details will update them for all past and future donations.")
      end
    end

    it "offers a receipt's AI memo suggestion on an item with no HCB code" do
      Receipt.create!(receiptable: item, user: create(:user), upload_method: :api, suggested_memo: "☕ Coffee from Cafe",
                      file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })
      create_session(create(:user, :make_admin), verified: true)

      get :show, params: { id: item.hashid }

      expect(response).to be_successful
      expect(response.body).to include(%(data-memo-suggestion-param="☕ Coffee from Cafe"))
      expect(response.body).to include(%(id="#{ActionView::RecordIdentifier.dom_id(item, :ai_memo)}"))
    end

    it "updates the counts on the item's ledger row when shown in a popover" do
      create_session(create(:user, :make_auditor), verified: true)
      target = "turbo-stream[action='replace'][targets='.badges_ledger_item_#{item.id}']"

      get :show, params: { id: item.hashid, frame: true }
      expect(Nokogiri::HTML5(response.body).at_css(target)).to be_present

      get :show, params: { id: item.hashid }
      expect(Nokogiri::HTML5(response.body).at_css(target)).to be_nil
    end

    it "links each CPT to its own page for an auditor" do
      cpt = create(:canonical_pending_transaction)
      cpt_item = cpt.reload.ledger_item
      cpt_item.ledger_mappings.delete_all
      create(:ledger_mapping, :on_primary, ledger:, ledger_item: cpt_item)
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: cpt_item.hashid }

      expect(response).to be_successful
      expect(response.body).to include(%(href="#{canonical_pending_transaction_path(cpt)}">CPT #{cpt.id}</a>))
    end

    it "shows a scheduled repayment before it has been sent" do
      source_event = create(:event, :with_positive_balance)
      expense = create(:canonical_transaction, event:, amount_cents: -100_00, category_slug: "food-fun")
      disbursement = DisbursementService::Create.new(
        name: "Paying back pizza",
        amount: "100.00",
        requested_by_id: create(:user, :make_admin).id,
        source_event_id: source_event.id,
        destination_event_id: event.id,
        scheduled_on: Date.tomorrow,
        transfer_type: "repayment",
        repaid_ledger_item_id: expense.ledger_item.id
      ).run
      # Scheduled transfers only reach the recipient once they're sent.
      expect(disbursement.incoming_disbursement.ledger_item).to be_nil
      outgoing_item = disbursement.outgoing_disbursement.ledger_item
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: expense.ledger_item.hashid }

      expect(response).to be_successful
      expect(response.body).to include("Repaid by")
      expect(response.body).to include(ledger_item_path(outgoing_item))
    end

    it "shows the Process button after the transfer can no longer be canceled" do
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:)
      ach_transfer.update_column(:aasm_state, "deposited")
      ach_item = ach_transfer.reload.ledger_item
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: ach_item.hashid }

      expect(response).to be_successful
      expect(response.body).to include(%(action="#{ach_start_approval_admin_path(ach_transfer)}"))
      expect(response.body).not_to include("Cancel transfer")
    end

    it "lets an admin reverse a deposited ACH transfer and come back here" do
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:, column_id: "acht_original")
      ach_transfer.update_column(:aasm_state, "deposited")
      ach_item = ach_transfer.reload.ledger_item
      create_session(create(:user, :make_admin), verified: true)

      get :show, params: { id: ach_item.hashid }

      expect(response).to be_successful
      expect(response.body).to include(%(action="#{reverse_ach_transfer_path(ach_transfer)}"))
      expect(response.body).to include(%(name="redirect_to")).and include(%(value="#{ledger_item_path(ach_item)}"))
    end

    it "hides the reverse button from an auditor" do
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:, column_id: "acht_original")
      ach_transfer.update_column(:aasm_state, "deposited")
      ach_item = ach_transfer.reload.ledger_item
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: ach_item.hashid }

      expect(response).to be_successful
      expect(response.body).not_to include(reverse_ach_transfer_path(ach_transfer))
    end

    it "renders a fee reimbursement group with the reimbursements topped up that week" do
      create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      group = create(:fee_reimbursement_group, key: "2026_42")
      invoice = create(:invoice)
      create(:fee_reimbursement, invoice:, fee_reimbursement_group: group, amount: 1_23)
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: group.ledger_item.hashid }

      expect(response).to be_successful
      expect(response.body).to include(group.memo)
      expect(response.body).to include("Stripe fee reimbursements")
      expect(response.body).to include(ERB::Util.html_escape(invoice.event.name))
      expect(response.body).to include("$1.23")
    end

    context "for a transfer staff process by hand" do
      let_it_be(:event) { create(:event, :with_positive_balance) }

      let_it_be(:wire) do
        stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
          .to_return_json(status: 200, body: { country_code: "DE" })
        create(:wire, :pending, event:)
      end

      let_it_be(:paypal_transfer) do
        # New PayPal transfers are refused at validation, so save past it to
        # stand in for one created before that.
        PaypalTransfer.new(
          event:,
          user: create(:user),
          amount_cents: 25_00,
          memo: "Stickers",
          payment_for: "Stickers",
          recipient_name: "Orpheus",
          recipient_email: "orpheus@example.com"
        ).tap { |transfer| transfer.save!(validate: false) }
      end

      def ledger_item_for(transfer)
        create(:ledger_item, linked_object: transfer).tap do |ledger_item|
          create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item:)
        end
      end

      [:make_auditor, :make_admin].each do |role|
        it "shows the Process button on a wire to a user with #{role.to_s.delete_prefix("make_")} access" do
          create_session(create(:user, role), verified: true)

          get :show, params: { id: ledger_item_for(wire).hashid }

          expect(response).to be_successful
          expect(response.body).to include(%(action="#{wire_process_admin_path(wire)}"))
        end

        it "shows the Process button on a PayPal transfer to a user with #{role.to_s.delete_prefix("make_")} access" do
          create_session(create(:user, role), verified: true)

          get :show, params: { id: ledger_item_for(paypal_transfer).hashid }

          expect(response).to be_successful
          expect(response.body).to include(%(action="#{paypal_transfer_process_admin_path(paypal_transfer)}"))
        end
      end
    end
  end

  context "as a reader (not a member)" do
    let_it_be(:reader_user) { create(:user) }

    before_all do
      create(:organizer_position, event:, user: reader_user, role: :reader)
    end

    before do
      create_session(reader_user, verified: true)
    end

    it "denies renaming" do
      patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "Nope" } }
      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(item.reload.memo).not_to eq("Nope")
    end

    it "denies disputing" do
      create(:canonical_transaction, amount_cents: -500, date: 10.days.ago, ledger_item_id: item.id)

      get :dispute, params: { item_id: item.hashid }

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end

  context "as an auditor" do
    before { create_session(create(:user, :make_auditor), verified: true) }

    describe "GET #show" do
      it "lists the item's comments and posts new ones to the item" do
        item = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code.ledger_item
        comment = create(:comment, commentable: item, content: "On the item")

        get :show, params: { id: item.hashid }

        expect(response).to be_successful
        page = Nokogiri::HTML5(response.body)
        expect(page.at_css("#comment-#{comment.hashid}")).to be_present
        expect(page.at_css("form[action='#{ledger_item_comments_path(item)}']")).to be_present
      end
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

      get :show, params: { id: outgoing.hashid }

      expect(response).to be_successful
      expect(response.body).not_to match(/other comments? from/)
    end

    it "leaves admin-only comments out for a member" do
      create(:comment, commentable: incoming)
      create_session(member, verified: true)

      get :show, params: { id: outgoing.hashid }

      expect(response.body).to match(/View 1 other comment\s+from Recipient Org/)
    end

    it "includes admin-only comments for an auditor" do
      create(:comment, commentable: incoming)
      create_session(create(:user, :make_auditor), verified: true)

      get :show, params: { id: outgoing.hashid }

      expect(response.body).to match(/View 2 other comments\s+from Recipient Org/)
    end
  end
end
