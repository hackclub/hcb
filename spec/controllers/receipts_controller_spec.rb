# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptsController do
  include SessionSupport

  describe "#create" do
    render_views

    # A card charge on an organization whose plan requires receipts
    def create_card_charge_item
      transaction = create(:canonical_pending_transaction, amount_cents: -100, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction))
      create(:canonical_pending_event_mapping, canonical_pending_transaction: transaction, event: create(:event))
      transaction.local_hcb_code.ledger_item.reload
    end

    it "swaps the receipt buttons on the item's ledger row for \"Uploaded!\"" do
      create_session(create(:user, :make_admin), verified: true)
      hcb_code = create(:canonical_pending_transaction).local_hcb_code
      ledger_item = hcb_code.ledger_item

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: hcb_code.ledger_item.id,
             upload_method: "receipts_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='receipt_action_ledger_item_#{ledger_item.id}']")
      expect(stream["action"]).to eq("replace")
      expect(stream.inner_html).to include("Uploaded!")
      expect(stream.inner_html).not_to include("Upload another receipt")
    end

    it "doesn't send the re-rendered no/lost link back to the upload endpoint" do
      create_session(create(:user, :make_admin), verified: true)
      ledger_item = create_card_charge_item
      expect(ledger_item).to be_missing_receipt
      # A failed upload re-renders the form while the item still has no receipt
      allow(::ReceiptService::Create).to receive(:new).and_raise(ActiveRecord::RecordInvalid)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      expect(response.body).to include("No/lost receipt?")
      link = Nokogiri::HTML5.fragment(response.body).at_css('a[href*="lost_receipt"]')
      expect(link["href"]).to eq(receiptable_lost_receipt_path(receiptable_type: "Ledger::Item", receiptable_id: ledger_item.id))
    end

    it "drops the no/lost link from the re-rendered form once the item has a receipt" do
      create_session(create(:user, :make_admin), verified: true)
      ledger_item = create_card_charge_item
      expect(ledger_item).to be_missing_receipt

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      expect(ledger_item.reload).not_to be_missing_receipt
      expect(response.body).to include("_receipt_upload_form")
      expect(response.body).not_to include("No/lost receipt?")
    end

    it "doesn't offer the no/lost link for a transaction that doesn't need a receipt" do
      create_session(create(:user, :make_admin), verified: true)
      # Incoming money never needs a receipt
      ledger_item = create(:canonical_pending_transaction, amount_cents: 1000).local_hcb_code.ledger_item
      expect(ledger_item).not_to be_missing_receipt
      allow(::ReceiptService::Create).to receive(:new).and_raise(ActiveRecord::RecordInvalid)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      expect(response.body).to include("_receipt_upload_form")
      expect(response.body).not_to include("No/lost receipt?")
    end

    it "streams the new receipt count into the item's ledger row" do
      create_session(create(:user, :make_admin), verified: true)
      hcb_code = create(:canonical_pending_transaction).local_hcb_code
      ledger_item = hcb_code.ledger_item

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: hcb_code.ledger_item.id,
             upload_method: "transaction_popover",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[targets='.badges_ledger_item_#{ledger_item.id}']")
      expect(stream["action"]).to eq("replace")
      expect(stream.inner_html).to include('aria-label="1 receipt"')
    end

    it "renders a dropped receipt in the popover opened from an organization ledger" do
      create_session(create(:user, :make_admin), verified: true)
      event = create(:event)
      charge = create(:raw_pending_stripe_transaction, amount_cents: -1000)
      hcb_code = create(:canonical_pending_transaction, event:, amount_cents: -1000, raw_pending_stripe_transaction: charge).local_hcb_code
      ledger_item = hcb_code.ledger_item
      request.headers["Referer"] = event_transactions_url(event, popover: hcb_code_path(hcb_code))

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_popover_drag_and_drop",
             popover: "HcbCode:#{hcb_code.hashid}",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      fragment = Nokogiri::HTML5.fragment(response.body)
      list_id = ActionView::RecordIdentifier.dom_id(hcb_code, :popover_receipts_list)
      list_stream = fragment.at_css("turbo-stream[action='replace'][target='#{list_id}']")
      expect(list_stream&.at_css("ul##{list_id} [data-receipt-id='#{ledger_item.reload.receipts.sole.id}']")&.text).to include("receipt.png")
      banner_id = ActionView::RecordIdentifier.dom_id(hcb_code, :popover_stripe_card_receipts)
      expect(fragment.at_css("turbo-stream[action='replace'][target='#{banner_id}'] p##{banner_id}")&.text&.squish).to eq("1 receipt added")
      expect(fragment.css("turbo-stream[target*='receipts_list']").size).to eq(1)
      expect(fragment.at_css("turbo-stream[target='#{ledger_item.id}_receipt_upload_form'] input[name='popover']")&.[]("value")).to eq("HcbCode:#{hcb_code.hashid}")
    end

    it "renders a dropped receipt in a Stripe refund's popover" do
      create_session(create(:user, :make_admin), verified: true)
      hcb_code = create(:canonical_pending_transaction).local_hcb_code
      ledger_item = hcb_code.ledger_item
      allow_any_instance_of(HcbCode).to receive(:stripe_refund?).and_return(true)
      request.headers["Referer"] = hcb_code_url(create(:canonical_pending_transaction).local_hcb_code)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_popover_drag_and_drop",
             popover: "HcbCode:#{hcb_code.hashid}",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      list_id = ActionView::RecordIdentifier.dom_id(hcb_code, :popover_receipts_list)
      list_stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[action='replace'][target='#{list_id}']")
      expect(list_stream&.at_css("ul##{list_id} [data-receipt-id='#{ledger_item.reload.receipts.sole.id}']")).to be_present
    end

    it "keeps receipt bin linking on the popover form of a ledger item with no HCB code" do
      create_session(create(:user, :make_admin), verified: true)
      ledger_item = create(:ledger_item)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_popover_drag_and_drop",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      form_stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='#{ledger_item.id}_receipt_upload_form']")
      expect(form_stream&.at_css("a[data-modal^='link_receipt_#{ActionView::RecordIdentifier.dom_id(ledger_item)}']")).to be_present
      expect(form_stream&.at_css("input[name='popover']")&.[]("value")).to be_blank
    end
  end

  describe "#create with a CSV" do
    render_views

    def upload_csv
      post(:create, params: {
             upload_method: "receipt_center",
             file: [fixture_file_upload("receipt.csv", "text/csv")]
           }, format: :turbo_stream)
    end

    def file_input
      form = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='receipt_upload_form'] template").inner_html
      Nokogiri::HTML5.fragment(form).at_css("input[type='file']")
    end

    it "saves an auditor's CSV to their receipt bin" do
      user = create(:user, :make_auditor)
      create_session(user, verified: true)

      expect { upload_csv }.to change(Receipt, :count).by(1)

      receipt = Receipt.last
      expect(receipt.user).to eq(user)
      expect(receipt.receiptable).to be_nil
      expect(receipt.file.content_type).to eq("text/csv")
      expect(receipt.file.filename.to_s).to eq("receipt.csv")
    end

    it "offers CSVs in an auditor's file picker" do
      create_session(create(:user, :make_auditor), verified: true)

      upload_csv

      expect(file_input["accept"].split(",")).to include(".csv")
    end

    it "turns away a CSV from someone who isn't an auditor" do
      create_session(create(:user), verified: true)

      expect { upload_csv }.not_to change(Receipt, :count)

      expect(response.body).to include("cannot be a CSV")
      expect(file_input["accept"].split(",")).not_to include(".csv")
    end
  end

  # Receipts are moving onto ledger items (#14106); the controller has to drive
  # the same HCB code specific streams and redirects from either receiptable.
  describe "#link_modal" do
    render_views

    it "lists the user's Receipt Bin as selectable cards, searchable by filename" do
      user = create(:user, :make_admin)
      create_session(user, verified: true)
      ledger_item = create(:canonical_pending_transaction).local_hcb_code.ledger_item
      (receipt, ) = ::ReceiptService::Create.new(uploader: user, attachments: [fixture_file_upload("receipt.png", "image/png")], upload_method: "receipt_center").run!

      get :link_modal, params: { receiptable_type: "Ledger::Item", receiptable_id: ledger_item.id }

      expect(response).to be_successful
      card = Nokogiri::HTML5.fragment(response.body).at_css("li[data-picker-receipt='#{receipt.id}'] .receipt--selectable")
      expect(card["data-receipt-filename"]).to eq("receipt.png")
      expect(card["data-receipt-select-target"]).to eq("receipt")
      expect(card.at_css(".receipt__name").text).to eq("receipt.png")
      # Picking a receipt is all the picker does: no links out, no delete
      expect(card.css("a, .receipt__actions")).to be_empty
    end

    # A page loads one picker per transaction, so its fields can't have ids
    it "gives the search box and the form's fields no ids" do
      user = create(:user, :make_admin)
      create_session(user, verified: true)
      ledger_item = create(:canonical_pending_transaction).local_hcb_code.ledger_item
      ::ReceiptService::Create.new(uploader: user, attachments: [fixture_file_upload("receipt.png", "image/png")], upload_method: "receipt_center").run!

      get :link_modal, params: { receiptable_type: "Ledger::Item", receiptable_id: ledger_item.id, popover: "HcbCode:1" }

      form = Nokogiri::HTML5.fragment(response.body).at_css("form")
      expect(form.css("input[type=text], input[type=hidden], select").pluck("id").compact).to be_empty
      expect(form.at_css("input[data-receipt-select-target=search]")["aria-label"]).to eq("Search receipts")
      expect(form.css("[name]").pluck("name")).to include("receipt_id", "receiptable_id", "receiptable_type", "show_link", "popover", "show_receipt_button", "show_author_img", "show_event_name")
    end

    # A page loads one picker per transaction, and the Receipt Bin lists the same receipts by `receipt_<id>`
    it "marks each receipt's row without an id" do
      user = create(:user, :make_admin)
      create_session(user, verified: true)
      ledger_item = create(:canonical_pending_transaction).local_hcb_code.ledger_item
      (receipt, ) = ::ReceiptService::Create.new(uploader: user, attachments: [fixture_file_upload("receipt.png", "image/png")], upload_method: "receipt_center").run!

      get :link_modal, params: { receiptable_type: "Ledger::Item", receiptable_id: ledger_item.id }

      list = Nokogiri::HTML5.fragment(response.body).at_css(".receipt-picker-list")
      expect(list.css("[id]").pluck("id").grep(/receipt_#{receipt.id}\z/)).to be_empty
      expect(list.at_css("li[data-picker-receipt='#{receipt.id}'] .receipt--selectable")).to be_present
    end
  end

  describe "with a Ledger::Item receiptable" do
    render_views

    let_it_be(:hcb_code) { create(:canonical_pending_transaction).local_hcb_code.reload }
    let(:ledger_item) { hcb_code.ledger_item }

    before { create_session(create(:user, :make_admin), verified: true) }

    it "#create attaches the receipt and streams the HCB code's receipt list and ledger row" do
      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "receipts_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      expect(Receipt.last.receiptable).to eq(ledger_item)
      expect(hcb_code.receipts.count).to eq(1)

      fragment = Nokogiri::HTML5.fragment(response.body)
      expect(fragment.at_css("turbo-stream[target='#{hcb_code.hashid}']")["action"]).to eq("replace")
      stream = fragment.at_css("turbo-stream[target='receipt_action_ledger_item_#{ledger_item.id}']")
      expect(stream.inner_html).to include("Uploaded!")
    end

    # A transaction's page lists the earlier charges of its subscription, and a
    # receipt can be dropped on any of those rows.
    describe "#create from an HCB code page" do
      def upload
        post(:create, params: {
               receiptable_type: "Ledger::Item",
               receiptable_id: ledger_item.id,
               upload_method: "receipts_page_drag_and_drop",
               show_receipt_button: "true",
               file: [fixture_file_upload("receipt.png", "image/png")]
             }, format: :turbo_stream)

        Nokogiri::HTML5.fragment(response.body)
      end

      it "updates the page's receipt list when the receipt is for that page's transaction" do
        request.headers["Referer"] = hcb_code_url(hcb_code)

        fragment = upload

        expect(fragment.at_css("turbo-stream[target='receipts_list']")).to be_present
        expect(fragment.at_css("turbo-stream[target='_receipts_list']")).to be_present
      end

      it "leaves the page's receipt list alone when the receipt is for another transaction listed on it" do
        request.headers["Referer"] = hcb_code_url(create(:canonical_pending_transaction).local_hcb_code)

        fragment = upload

        expect(Receipt.last.receiptable).to eq(ledger_item)
        expect(fragment.at_css("turbo-stream[target='receipts_list']")).to be_nil
        expect(fragment.at_css("turbo-stream[target='_receipts_list']")).to be_nil
        expect(fragment.at_css("turbo-stream[target='_stripe_card_receipts']")).to be_nil
        expect(fragment.at_css("turbo-stream[target='#{hcb_code.hashid}']").inner_html).to include("Uploaded!")
      end
    end

    it "#link from another transaction's HCB code page doesn't add the receipt to that page's list" do
      receipt = ::ReceiptService::Create.new(
        receiptable: nil,
        uploader: User.last,
        attachments: [fixture_file_upload("receipt.png", "image/png")],
        upload_method: :receipts_page
      ).run!.first
      request.headers["Referer"] = hcb_code_url(create(:canonical_pending_transaction).local_hcb_code)

      post(:link, params: {
             receipt_id: receipt.id,
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id
           }, format: :turbo_stream)

      expect(receipt.reload.receiptable).to eq(ledger_item)
      expect(Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='receipts_list']")).to be_nil
    end

    it "#create shows a failed upload in the page's flash" do
      allow(::ReceiptService::Create).to receive(:new).and_raise(ActiveRecord::RecordInvalid)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "receipts_page_drag_and_drop",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='flash-container']")
      expect(stream.inner_html).to include("There was an error uploading your receipt")
    end

    it "#create re-renders a transaction's upload form after a failed upload, so it isn't left on Uploading..." do
      allow(::ReceiptService::Create).to receive(:new).and_raise(ActiveRecord::RecordInvalid)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='#{ledger_item.id}_receipt_upload_form']")
      expect(stream.inner_html).to include("Upload failed. Try again.")
    end

    it "#create keeps drop-anywhere on a transaction page's re-rendered form" do
      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_page_drag_and_drop",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      form = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[target='#{ledger_item.id}_receipt_upload_form'] template").inner_html
      expect(form).to include("anywhere on this page")
      expect(form).not_to include("my-inbox-dropzone")
    end

    it "#create shows the error, not a 500, when upload_method is missing" do
      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      expect(response).to have_http_status(:unprocessable_content)
      fragment = Nokogiri::HTML5.fragment(response.body)
      expect(fragment.at_css("turbo-stream[target='flash-container']").inner_html).to include("There was an error uploading your receipt")
      # A re-rendered form would carry the blank upload_method and fail again
      expect(fragment.at_css("turbo-stream[target='#{ledger_item.id}_receipt_upload_form']")).to be_nil
    end

    it "#create re-renders an expense's receipts after a failed upload, so its button isn't left on Uploading..." do
      allow(::ReceiptService::Create).to receive(:new).and_raise(ActiveRecord::RecordInvalid)
      expense = create(:reimbursement_expense)

      post(:create, params: {
             receiptable_type: "Reimbursement::Expense",
             receiptable_id: expense.id,
             upload_method: "expense_report",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      expect(response).to have_http_status(:unprocessable_content)
      fragment = Nokogiri::HTML5.fragment(response.body)
      expect(fragment.at_css("turbo-stream[target='receipts_for_#{expense.id}']")["action"]).to eq("replace")
      expect(fragment.at_css("turbo-stream[target='#{expense.id}_receipt_upload_form']")).to be_nil
    end

    it "#link takes the receipt's bin card out before re-rendering the expense's gallery, so the picked card stays" do
      receipt = ::ReceiptService::Create.new(
        receiptable: nil,
        uploader: User.last,
        attachments: [fixture_file_upload("receipt.png", "image/png")],
        upload_method: :receipts_page
      ).run!.first
      expense = create(:reimbursement_expense)

      post(:link, params: {
             receipt_id: receipt.id,
             receiptable_type: "Reimbursement::Expense",
             receiptable_id: expense.id
           }, format: :turbo_stream)

      expect(receipt.reload.receiptable).to eq(expense)
      streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream").to_a
      gallery = streams.index { |stream| stream["target"] == "receipts_for_#{expense.id}" }
      expect(streams[gallery].at_css("#receipt_#{receipt.id}.receipt--card")).to be_present
      # The gallery's card has the same DOM id as the one in the Receipt Bin; a remove after the replace would delete it
      removes = streams.each_index.select { |i| streams[i]["action"] == "remove" && streams[i]["target"] == "receipt_#{receipt.id}" }
      expect(removes).to be_present
      expect(removes).to all(be < gallery)
    end

    [nil, "HcbCode:1"].each do |popover|
      it "#link takes the receipt out of every picker on the page#{" from a popover" if popover}" do
        receipt = ::ReceiptService::Create.new(
          receiptable: nil,
          uploader: User.last,
          attachments: [fixture_file_upload("receipt.png", "image/png")],
          upload_method: :receipts_page
        ).run!.first
        request.headers["Referer"] = my_inbox_url

        params = { receipt_id: receipt.id, receiptable_type: "Ledger::Item", receiptable_id: ledger_item.id, popover: }.compact
        post(:link, params:, format: :turbo_stream)

        streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream")
        # `target` only reaches the first element with an id; `targets` reaches them all
        expect(streams.select { |stream| stream["action"] == "remove" }.pluck("targets")).to include("[data-picker-receipt='#{receipt.id}']")
        expect(streams.pluck("target")).not_to include("modal_receipt_#{receipt.id}")
        # The Receipt Bin's card still goes by its id
        expect(streams.select { |stream| stream["action"] == "remove" }.pluck("target")).to include("receipt_#{receipt.id}")
      end
    end

    it "#link from a transaction page keeps the picked card in its re-rendered list" do
      receipt = ::ReceiptService::Create.new(
        receiptable: nil,
        uploader: User.last,
        attachments: [fixture_file_upload("receipt.png", "image/png")],
        upload_method: :receipts_page
      ).run!.first
      request.headers["Referer"] = ledger_item_url(ledger_item)

      post(:link, params: {
             receipt_id: receipt.id,
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id
           }, format: :turbo_stream)

      streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream").to_a
      list = streams.index { |stream| stream["target"] == "_receipts_list" }
      expect(streams[list].at_css("#receipt_#{receipt.id}.receipt--card")).to be_present
      removes = streams.each_index.select { |i| streams[i]["action"] == "remove" && streams[i]["target"] == "receipt_#{receipt.id}" }
      expect(removes).to all(be < list)
    end

    it "#create doesn't show an expense's receipts to someone who can't upload to it" do
      expense = create(:reimbursement_expense)
      create_session(create(:user), verified: true)

      post(:create, params: {
             receiptable_type: "Reimbursement::Expense",
             receiptable_id: expense.id,
             upload_method: "expense_report",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      fragment = Nokogiri::HTML5.fragment(response.body)
      expect(expense.receipts).to be_empty
      expect(fragment.at_css("turbo-stream[target='receipts_for_#{expense.id}']")).to be_nil
    end

    it "#create doesn't re-render a transaction's form for someone who can't upload to it" do
      create_session(create(:user), verified: true)

      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "transaction_page",
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :turbo_stream)

      fragment = Nokogiri::HTML5.fragment(response.body)
      expect(ledger_item.receipts).to be_empty
      # Not a 2xx, so the page's form resets itself instead of staying on "Uploading…"
      expect(response).to have_http_status(:unprocessable_content)
      expect(fragment.at_css("turbo-stream[target='flash-container']")).to be_present
      expect(fragment.at_css("turbo-stream[target='#{ledger_item.id}_receipt_upload_form']")).to be_nil
    end

    it "#create links the flash to the HCB code page" do
      post(:create, params: {
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             upload_method: "receipts_page",
             show_link: true,
             file: [fixture_file_upload("receipt.png", "image/png")]
           }, format: :html)

      expect(flash[:success][:link]).to eq(hcb_code_path(hcb_code))
    end

    it "#link attaches a receipt from the bin and links the flash to the HCB code page" do
      receipt = ::ReceiptService::Create.new(
        receiptable: nil,
        uploader: User.last,
        attachments: [fixture_file_upload("receipt.png", "image/png")],
        upload_method: :receipts_page
      ).run!.first

      post(:link, params: {
             receipt_id: receipt.id,
             receiptable_type: "Ledger::Item",
             receiptable_id: ledger_item.id,
             show_link: true
           }, format: :html)

      expect(receipt.reload.receiptable).to eq(ledger_item)
      expect(hcb_code.receipts).to contain_exactly(receipt)
      expect(flash[:success][:link]).to eq(hcb_code_path(hcb_code))
    end
  end

  describe "activity for removing a receipt from a transaction" do
    let(:user) { create(:user, :make_admin) }
    let(:uploader) { create(:user) }
    let(:event) { create(:event) }
    let(:ledger_item) { create(:canonical_pending_transaction, event:, memo: "Figma subscription").local_hcb_code.reload.ledger_item }

    before { create_session(user, verified: true) }

    def receipt_activities = PublicActivity::Activity.where("key LIKE 'receipt.%'")

    it "#destroy logs one receipt.destroy on the ledger item, owned by the deleter" do
      receipt = create_bin_receipt(user: uploader)
      receipt.update!(receiptable: ledger_item)

      delete :destroy, params: { id: receipt.id }, format: :turbo_stream

      expect(Receipt.exists?(receipt.id)).to be(false)
      expect(receipt_activities.sole).to have_attributes(
        key: "receipt.destroy", trackable: ledger_item, owner: user, recipient: nil, event_id: event.id
      )
      expect(receipt_activities.sole.parameters).to eq(uploaded_by_id: uploader.id)
    end

    it "#destroy logs nothing for a receipt in the bin" do
      receipt = create_bin_receipt(user:)

      expect { delete :destroy, params: { id: receipt.id }, format: :turbo_stream }.not_to change(receipt_activities, :count)
    end

    it "#destroy logs nothing for a receipt on an expense" do
      receipt = create_bin_receipt(user:)
      receipt.update!(receiptable: create(:reimbursement_expense))

      expect { delete :destroy, params: { id: receipt.id }, format: :turbo_stream }.not_to change(receipt_activities, :count)
      expect(Receipt.exists?(receipt.id)).to be(false)
    end

    it "#reverse logs one receipt.unlinked when the receipt was linked by hand" do
      receipt = create_bin_receipt(user:)
      receipt.update!(receiptable: ledger_item)

      post :reverse, params: { id: receipt.id }, format: :turbo_stream

      expect(receipt.reload.receiptable).to be_nil
      expect(receipt_activities.sole).to have_attributes(key: "receipt.unlinked", trackable: ledger_item, owner: user, event_id: event.id)
    end

    it "#reverse logs one receipt.unlinked when the receipt came from a suggestion" do
      receipt = create_bin_receipt(user:)
      pairing = SuggestedPairing.create!(receipt:, ledger_item:, distance: 1)
      pairing.mark_accepted!

      post :reverse, params: { id: receipt.id }, format: :turbo_stream

      expect(pairing.reload).to be_reversed
      expect(receipt.reload.receiptable).to be_nil
      expect(receipt_activities.sole).to have_attributes(key: "receipt.unlinked", trackable: ledger_item, owner: user)
    end

    it "#reverse logs nothing for a receipt already in the bin" do
      receipt = create_bin_receipt(user:)

      expect { post :reverse, params: { id: receipt.id }, format: :turbo_stream }.not_to change(receipt_activities, :count)
    end
  end

  describe "#create with a signed upload link" do
    render_views

    let(:event) { create(:event) }
    let(:hcb_code) do
      cpt = create(:canonical_pending_transaction, amount_cents: -1234, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction))
      create(:canonical_pending_event_mapping, canonical_pending_transaction: cpt, event:)
      cpt.local_hcb_code.reload
    end
    let(:ledger_item) { hcb_code.ledger_item }
    let(:secret) { hcb_code.signed_id(purpose: :receipt_upload, expires_in: 1.day) }

    before do
      ::ReceiptService::Create.new(
        receiptable: ledger_item,
        uploader: create(:user, full_name: "Existing Uploader"),
        attachments: [Rack::Test::UploadedFile.new(file_fixture("receipt.png"), "image/png", original_filename: "existing-secret.png")],
        upload_method: :receipts_page
      ).run!
    end

    def upload(format: :turbo_stream, **overrides)
      post(:create, params: {
        receiptable_type: "Ledger::Item",
        receiptable_id: ledger_item.id,
        upload_method: "attach_receipt_page",
        popover: "x",
        s: secret,
        file: [fixture_file_upload("receipt.png", "image/png")]
      }.merge(overrides), format:)
    end

    def streams
      Nokogiri::HTML5.fragment(response.body).css("turbo-stream")
    end

    def expect_only_flash_and_form
      expect(streams.pluck("target")).to eq(["flash-container", "flash-container-mobile", "#{ledger_item.id}_receipt_upload_form"])
      expect(response.body).not_to include("existing-secret.png")
      expect(response.body).not_to include("Existing")
      expect(response.body).not_to include("/rails/active_storage/blobs")
      form = streams.last
      expect(form.at_css("input[name='s']")["value"]).to eq(secret)
      expect(form.at_css("input[name='upload_method']")["value"]).to eq("attach_receipt_page")
      expect(form.at_css("input[type='file']")["disabled"]).to be_nil
    end

    %w[attach_receipt_page transaction_popover receipts_page transaction_page].each do |upload_method|
      it "only confirms a signed-out #{upload_method} upload, and lets them upload again" do
        2.times do
          expect { upload(upload_method:) }.to change { ledger_item.receipts.count }.by(1)

          expect(response).to have_http_status(:ok)
          expect_only_flash_and_form
          expect(streams.first.text).to include("Receipt added!")
        end
      end
    end

    it "shows nothing more when the request comes from the transaction's own page" do
      [hcb_code_url(hcb_code), ledger_item_url(ledger_item)].each do |referrer|
        request.headers["Referer"] = referrer
        upload(popover: nil)

        expect_only_flash_and_form
      end
    end

    it "shows nothing more to a signed-in user who only has the link" do
      create_session(create(:user), verified: true)

      upload

      expect_only_flash_and_form
    end

    it "shows nothing more when the upload fails" do
      allow(::ReceiptService::Create).to receive(:new).and_raise(ActiveRecord::RecordInvalid)

      upload

      expect(response).to have_http_status(:unprocessable_content)
      expect_only_flash_and_form
      expect(streams.first.text).to include("There was an error uploading your receipt")
      expect(streams.last.text).to include("Upload failed. Try again.")
    end

    it "goes back to the link's page after an HTML upload, even without a referrer" do
      upload(format: :html)

      expect(response).to redirect_to(attach_receipt_hcb_code_path(hcb_code, s: secret))
      expect(flash[:success]).to eq("Receipt added!")
    end

    it "goes back to the link's page rather than the card grant" do
      card_grant = build_stubbed(:card_grant)
      allow_any_instance_of(HcbCode).to receive(:stripe_card).and_return(instance_double(StripeCard, card_grant:))

      upload(format: :html)

      expect(response).to redirect_to(attach_receipt_hcb_code_path(hcb_code, s: secret))
    end

    it "refuses a link for another transaction" do
      other = create(:canonical_pending_transaction).local_hcb_code

      expect { upload(s: other.signed_id(purpose: :receipt_upload)) }.not_to change(Receipt, :count)

      expect(streams.pluck("target")).to eq(["flash-container", "flash-container-mobile"])
    end

    it "still updates the receipt list for a member of the organization" do
      user = create(:user)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      upload(popover: "HcbCode:#{hcb_code.hashid}", upload_method: "transaction_popover")

      list_id = ActionView::RecordIdentifier.dom_id(hcb_code, :popover_receipts_list)
      expect(streams.find { it["target"] == list_id }.inner_html).to include("existing-secret.png")
      expect(streams.pluck("target")).to include(hcb_code.hashid, "#{ledger_item.id}_receipt_upload_form")
      expect(streams.pluck("target")).not_to include("flash-container")
    end
  end

  context "models including Receiptable" do
    it "are explicitly registered" do
      Rails.application.eager_load!
      ApplicationRecord.descendants
                       .filter { _1.include?(Receiptable) }
                       .each do |klass|
        # A transaction's receipts go on its ledger item, not its HCB code (#14106).
        next if klass == HcbCode
        # The v3 API's read-only HcbCode subclass, which inherits Receiptable.
        next if klass == Api::Models::CardCharge

        expect(ReceiptsController::RECEIPTABLE_TYPE_MAP).to have_key(klass.to_s)
      end
    end

    it "do not include HcbCode" do
      expect(ReceiptsController::RECEIPTABLE_TYPE_MAP).not_to have_key("HcbCode")
    end
  end
end
