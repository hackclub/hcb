# frozen_string_literal: true

require "rails_helper"

RSpec.describe PopoverHelper, type: :helper do
  describe "#admin_process_popover_data" do
    before { allow(helper).to receive(:admin_popovers_enabled?).and_return(true) }

    # One row per transfer type the admin tables can open in the popover. Built,
    # not created, so this doesn't need a factory for each model.
    usd = { amount: 12_345 }
    with_currency = { amount_cents: 12_345, currency: "USD" }

    [
      [AchTransfer, "ACH transfer", "ach_transfer_process_7", "ach_start_approval", usd],
      [Wire, "Wire", "wire_process_7", "wire_process", with_currency],
      [WiseTransfer, "Wise transfer", "wise_transfer_process_7", "wise_transfer_process", with_currency],
      [PaypalTransfer, "PayPal transfer", "paypal_transfer_process_7", "paypal_transfer_process", { amount_cents: 12_345 }],
      [IncreaseCheck, "Check", "increase_check_process_7", "increase_check_process", usd],
      [Disbursement, "Disbursement", "disbursement_process_7", "disbursement_process", usd],
      [Invoice, "Invoice", "invoice_process_7", "invoice_process", { item_amount: 12_345 }],
      [CanonicalTransaction, "Transaction", "canonical_transaction_process_7", "transaction", { amount_cents: 12_345 }],
      [GSuite, "Google Workspace", "g_suite_process_7", "google_workspace_process", { domain: "example.com" }],
    ].each do |klass, label, frame_id, route_segment, attrs|
      it "points the popover at #{klass.name}'s process screen" do
        data = helper.admin_process_popover_data(klass.new(id: 7, **attrs))

        expect(data[:modal]).to eq("shared_popover")
        expect(data[:popover_frame_id]).to eq(frame_id)
        expect(data[:popover_src]).to include(route_segment)
        # The frame src, the pushed URL and the pop-out link are all the same
        # screen — the popover just renders it without the admin layout.
        expect(data[:popover_state_url]).to eq(data[:popover_src])
        expect(data[:popover_external_link]).to eq(data[:popover_src])
        expect(data[:popover_title]).to start_with("#{label} #7 · ")
      end
    end

    it "names the organization as a subtitle, keeping the title short" do
      event = build_stubbed(:event, name: "ExpensiCon 2023 (Non-Transparent Event)")
      transfer = AchTransfer.new(id: 7, amount: 12_345)
      allow(transfer).to receive(:event).and_return(event)

      data = helper.admin_process_popover_data(transfer)

      expect(data[:popover_title]).to eq("ACH transfer #7 · $123.45")
      expect(data[:popover_subtitle]).to eq("ExpensiCon 2023 (Non-Transparent Event)")
      expect(data[:popover_subtitle_url]).to eq(event_path(event))
    end

    it "points an invoice at its numeric id, not its slug, since invoice_process can't find by slug" do
      invoice = Invoice.new(id: 7, item_amount: 12_345, slug: "some-sponsor-sponsorship-open")

      data = helper.admin_process_popover_data(invoice)

      expect(data[:popover_src]).to eq(invoice_process_admin_path(7))
    end

    it "returns nothing for a record with no process screen" do
      expect(helper.admin_process_popover_data(Event.new(id: 1))).to eq({})
    end

    it "titles a Google Workspace by its domain, since it has no amount" do
      data = helper.admin_process_popover_data(GSuite.new(id: 7, domain: "example.com"))

      expect(data[:popover_title]).to eq("Google Workspace #7 · example.com")
    end

    it "returns nothing when the viewer isn't an admin" do
      allow(helper).to receive(:admin_popovers_enabled?).and_return(false)

      expect(helper.admin_process_popover_data(AchTransfer.new(id: 7, amount: 1))).to eq({})
    end
  end

  describe "#admin_popover_data_for" do
    before { allow(helper).to receive(:admin_popovers_enabled?).and_return(true) }

    it "adds the organization without touching the user-facing title" do
      event = build_stubbed(:event, name: "ExpensiCon 2023")
      hcb_code = HcbCode.new(hcb_code: "HCB-100-1", event:)
      allow(helper).to receive(:hcb_code_popover_data).with(hcb_code, title: nil)
                                                      .and_return({ popover_title: "Donation of $5.00" })

      data = helper.admin_popover_data_for(hcb_code)

      expect(data[:popover_title]).to eq("Donation of $5.00")
      expect(data[:popover_subtitle]).to eq("ExpensiCon 2023")
      expect(data[:popover_subtitle_url]).to eq(event_path(event))
    end

    it "doesn't fall back to an unmapped HCB code's transactions for the organization" do
      hcb_code = HcbCode.new(hcb_code: "HCB-100-1")
      allow(helper).to receive(:hcb_code_popover_data).and_return({ popover_title: "Donation of $5.00" })
      expect(hcb_code).not_to receive(:events)

      data = helper.admin_popover_data_for(hcb_code)

      expect(data).not_to have_key(:popover_subtitle)
    end

    it "titles a transfer from its own columns" do
      wire = build_stubbed(:wire, memo: "Venue deposit", amount_cents: 1_234_00)
      create(:hcb_code, hcb_code: wire.hcb_code)

      data = helper.admin_popover_data_for(wire)

      expect(data[:modal]).to eq("shared_popover")
      expect(data[:popover_title]).to eq("Venue deposit · $1,234.00")
    end

    it "titles a foreign-currency transfer in its own currency, not dollars" do
      euros = build_stubbed(:wire, memo: "Venue deposit", amount_cents: 1_234_00, currency: "EUR")
      yen = build_stubbed(:wire, memo: "Venue deposit", amount_cents: 123_400, currency: "JPY")
      [euros, yen].each { |wire| create(:hcb_code, hcb_code: wire.hcb_code) }

      expect(helper.admin_popover_data_for(euros)[:popover_title]).to eq("Venue deposit · €1,234.00 EUR")
      expect(helper.admin_popover_data_for(yen)[:popover_title]).to eq("Venue deposit · ¥123,400 JPY")
    end

    it "doesn't create an HCB code just to render a popover" do
      wire = build_stubbed(:wire)

      expect { expect(helper.admin_popover_data_for(wire)).to eq({}) }.not_to change(HcbCode, :count)
    end

    it "opens the ledger item, not the HCB code, for rows that link to the ledger item" do
      wire = build_stubbed(:wire, memo: "Venue deposit", amount_cents: 1_234_00)
      item = Ledger::Item.new
      allow(item).to receive(:hcb_code).and_return(HcbCode.new(hcb_code: "HCB-100-1"))
      allow(wire).to receive(:ledger_item).and_return(item)
      allow(helper).to receive(:ledger_item_popover_data).and_return({ modal: "shared_popover" })
      allow(helper).to receive(:hcb_code_popover_data)

      helper.admin_popover_data_for(wire, ledger_item: true)

      expect(helper).to have_received(:ledger_item_popover_data).with(item, title: "Venue deposit · $1,234.00")
      expect(helper).not_to have_received(:hcb_code_popover_data)
    end

    it "takes the HCB code from a preloaded `hcb_codes:` lookup instead of querying" do
      wire = build_stubbed(:wire, memo: "Venue deposit", amount_cents: 1_234_00)
      hcb_codes = { wire.hcb_code => create(:hcb_code, hcb_code: wire.hcb_code) }
      allow(HcbCode).to receive(:find_by).and_call_original

      expect(helper.admin_popover_data_for(wire, hcb_codes:)[:popover_title]).to eq("Venue deposit · $1,234.00")
      expect(helper.admin_popover_data_for(build_stubbed(:wire), hcb_codes:)).to eq({})
      expect(HcbCode).not_to have_received(:find_by)
    end

    it "points the full-page link at the row's own page when asked" do
      wire = build_stubbed(:wire)
      create(:hcb_code, hcb_code: wire.hcb_code)

      data = helper.admin_popover_data_for(wire, external_link: "/disbursements/1")

      expect(data[:popover_external_link]).to eq("/disbursements/1")
    end

    it "omits the subtitle for records with no organization" do
      legal_entity = LegalEntity.new(id: 3)
      allow(helper).to receive(:legal_entity_popover_data).with(legal_entity)
                                                          .and_return({ popover_title: "Payment information for Orpheus" })

      data = helper.admin_popover_data_for(legal_entity)

      expect(data[:popover_title]).to eq("Payment information for Orpheus")
      expect(data).not_to have_key(:popover_subtitle)
      expect(data).not_to have_key(:popover_subtitle_url)
    end
  end

  describe "#recurring_donation_popover_data" do
    it "opens the donation's own page framed, titled by donor and monthly amount" do
      allow(helper).to receive(:admin_popovers_enabled?).and_return(true)
      event = build_stubbed(:event, name: "Bay Area Hacks")
      donation = RecurringDonation.new(id: 9, url_hash: "abc123", name: "Abbey Grimes", anonymous: true, amount: 25_00)
      allow(donation).to receive(:event).and_return(event)

      data = helper.admin_popover_data_for(donation)

      expect(data[:modal]).to eq("shared_popover")
      expect(data[:popover_title]).to eq("Abbey Grimes · $25.00/month")
      expect(data[:popover_subtitle]).to eq("Bay Area Hacks")
      expect(data[:popover_frame_id]).to eq("recurring_donation_9")
      expect(data[:popover_src]).to eq(recurring_donation_path("abc123", frame: true))
      expect(data[:popover_state_url]).to eq(recurring_donation_path("abc123"))
    end
  end

  describe "#stripe_card_popover_data" do
    let_it_be(:stripe_card) { create(:stripe_card, :with_stripe_id) }
    let_it_be(:viewer) { create(:user) }

    before do
      # Helper specs don't run through a controller, so wire up
      # `allowed_to?` the way ApplicationController does.
      user = viewer
      helper.singleton_class.define_method(:allowed_to?) do |rule, record|
        ActionPolicy.lookup(record).new(record, user:).apply(rule)
      end
    end

    it "opens a regular card in the popover" do
      data = helper.stripe_card_popover_data(stripe_card)

      expect(data[:modal]).to eq("shared_popover")
      expect(data[:popover_src]).to eq(stripe_card.popover_path)
      expect(data[:popover_frame_id]).to eq("stripe_card_#{stripe_card.public_id}")
    end

    context "with a grant card" do
      before do
        allow_any_instance_of(CardGrant).to receive(:transfer_money)
        create(:card_grant, stripe_card:)
      end

      # StripeCardsController#show redirects non-auditors to the card grant page,
      # which has no turbo frame for the popover to load, so the card has to open
      # as a full page.
      it "skips the popover for non-auditors" do
        expect(helper.stripe_card_popover_data(stripe_card)).to eq({ turbo_frame: "_top" })
      end

      it "keeps the popover for auditors, who stay on the card page" do
        viewer.update!(access_level: :auditor)

        data = helper.stripe_card_popover_data(stripe_card)

        expect(data[:modal]).to eq("shared_popover")
        expect(data[:popover_frame_id]).to eq("stripe_card_#{stripe_card.public_id}")
      end
    end
  end

  describe "#ledger_item_popover_data" do
    let_it_be(:event) { create(:event) }
    let_it_be(:item) { create(:ledger_item) }
    let_it_be(:user) { create(:user) }

    before do
      create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item)

      # Helper specs don't run through a controller, so wire up
      # `allowed_to?` the way ApplicationController does.
      current_user = user
      helper.singleton_class.define_method(:allowed_to?) do |rule, record|
        ActionPolicy.lookup(record).new(record, user: current_user).apply(rule)
      end
    end

    # Ledger::ItemsController#show serves the page to anyone the policy
    # allows, so the popover has to agree with the page or a member gets the
    # HCB code popover from a row and the ledger item page from its link.
    it "opens the ledger item for a member who can view its page" do
      create(:organizer_position, event:, user:, role: :member)

      data = helper.ledger_item_popover_data(item)

      expect(data[:modal]).to eq("shared_popover")
      expect(data[:popover_src]).to eq(item.popover_path)
      expect(data[:popover_frame_id]).to eq(item.public_id)
      expect(data[:popover_state_url]).to eq(ledger_item_path(item))
    end

    it "falls back to the HCB code popover for a user who can't view the page" do
      hcb_code = create(:hcb_code, ledger_item: item)

      data = helper.ledger_item_popover_data(item)

      expect(data[:popover_src]).to eq(hcb_code.popover_path)
      expect(data[:popover_frame_id]).to eq(hcb_code.public_id)
    end

    # The fallback must never hand out the ledger item's own frame or URLs:
    # those are for people Ledger::ItemPolicy#show? lets in.
    shared_examples "the HCB code popover" do
      it "points every URL at the HCB code and keeps the caller's titles", :aggregate_failures do
        hcb_code = create(:hcb_code, ledger_item: item)

        data = helper.ledger_item_popover_data(item, title: "Custom title", state_title: "Custom state title")

        expect(data).to include(
          modal: "shared_popover",
          popover_src: hcb_code.popover_path,
          popover_frame_id: hcb_code.public_id,
          popover_state_url: hcb_code_path(hcb_code),
          popover_external_link: hcb_code_path(hcb_code),
          popover_title: "Custom title",
          popover_state_title: "Custom state title"
        )
        expect(data.values.map(&:to_s)).not_to include(item.popover_path, item.public_id, ledger_item_path(item))
      end

      it "opens a plain link when the item has no HCB code" do
        expect(helper.ledger_item_popover_data(item)).to eq({ turbo: false })
      end
    end

    context "for a signed out visitor" do
      let(:user) { nil }

      it_behaves_like "the HCB code popover"
    end

    context "for a member of another organization" do
      before { create(:organizer_position, event: create(:event), user:, role: :manager) }

      it_behaves_like "the HCB code popover"
    end

    context "for a member of a sub-organization looking at the parent's item" do
      before { create(:organizer_position, event: create(:event, parent: event), user:, role: :manager) }

      it_behaves_like "the HCB code popover"
    end

    it "opens the ledger item for a reader of the parent organization", :aggregate_failures do
      parent = create(:event)
      event.update!(parent:)
      create(:organizer_position, event: parent, user:, role: :reader)
      create(:hcb_code, ledger_item: item)

      data = helper.ledger_item_popover_data(item.reload, title: "Custom title")

      expect(data[:popover_frame_id]).to eq(item.public_id)
      expect(data[:popover_src]).to eq(item.popover_path)
      expect(data[:popover_external_link]).to eq(ledger_item_path(item))
      expect(data[:popover_title]).to eq("Custom title")
    end
  end

  describe "#ledger_audit_popover_data" do
    it "opens the audit, which walks through its tasks in the frame" do
      audit = Admin::LedgerAudit.new(id: 3, start: Date.new(2026, 11, 18))

      data = helper.ledger_audit_popover_data(audit)

      expect(data[:popover_src]).to eq(admin_ledger_audit_path(3))
      expect(data[:popover_frame_id]).to eq("admin_ledger_audit_3")
      expect(data[:popover_title]).to eq("Ledger audit · Week of Nov 16")
    end
  end

  describe "#common_document_popover_data" do
    it "asks the document page for its frame" do
      document = Document.new(id: 14, slug: "common-handbook", name: "Handbook")

      data = helper.common_document_popover_data(document)

      expect(data[:popover_src]).to eq(document_path(document, frame: true))
      expect(data[:popover_frame_id]).to eq("document_14")
      expect(data[:popover_external_link]).to eq(document_path(document))
    end
  end

end
