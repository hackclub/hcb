# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::InvoicesController do
  include SessionSupport

  let_it_be(:organizer) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [organizer]) }
  let_it_be(:legal_entity) { create(:legal_entity) }
  let_it_be(:payee) { create(:payee, event:, legal_entity:) }
  let_it_be(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }

  before do
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
    Flipper.enable(:contractors_2026_12_29, event)
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  def invoice_params(**overrides)
    {
      payroll_position_id: position.hashid,
      payroll_invoice: {
        name: "Engineering hours",
        amount: "50.00",
        start_date: position.start_date.iso8601,
        end_date: (position.start_date + 6.days).iso8601,
        file: [fixture_file_upload("receipt.png", "image/png")]
      }.merge(overrides)
    }
  end

  def stub_balance(cents)
    allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(cents)
  end

  describe "POST #create" do
    context "as an organizer uploading on the contractor's behalf" do
      before { create_session(organizer, verified: true) }

      it "approves and pays the invoice without emailing the manager" do
        stub_balance(100_00)

        expect { post :create, params: invoice_params }
          .to change(Payment, :count).by(1)
          .and have_enqueued_mail(Payroll::InvoiceMailer, :submitted).exactly(0).times

        invoice = Payroll::Invoice.sole
        expect(invoice).to be_approved
        expect(invoice.reviewed_by).to eq(organizer)
        expect(invoice.payment.amount_cents).to eq(50_00)
        expect(invoice.payment.receipts.count).to eq(1)
      end

      it "creates nothing when the balance won't cover it" do
        stub_balance(10_00)

        expect { post :create, params: invoice_params }
          .to have_enqueued_mail(Payroll::InvoiceMailer, :submitted).exactly(0).times

        expect(response).to have_http_status(:unprocessable_content)
        expect([Payroll::Invoice.count, Payment.count, Receipt.count]).to eq([0, 0, 0])
      end

      it "re-renders only the form inside its modal, without the validation prefix" do
        stub_balance(10_00)

        post :create, params: invoice_params

        expect(response.media_type).to eq(Mime[:turbo_stream])
        expect(response.body).to include(%(target="#{ActionView::RecordIdentifier.dom_id(position, :invoice_form)}"))
        expect(flash.now[:error]).to eq("Your organization doesn't have enough money to pay this invoice. Your balance is $10.00.")
      end

      it "rejects non-positive and non-numeric amounts" do
        stub_balance(100_00)

        %w[0 -50.00 abc].each do |amount|
          post :create, params: invoice_params(amount:)

          expect(response).to have_http_status(:unprocessable_content)
          expect(flash.now[:error]).to eq("Amount must be greater than 0")
          expect([Payroll::Invoice.count, Payment.count]).to eq([0, 0])
        end
      end

      it "rejects dates outside the contract period, which the date picker alone can't enforce" do
        stub_balance(100_00)

        [
          { start_date: (position.start_date - 1.day).iso8601 },
          { end_date: (position.end_date + 1.day).iso8601 },
          { start_date: "not-a-date" },
          { start_date: (position.start_date + 2.days).iso8601, end_date: (position.start_date + 1.day).iso8601 }
        ].each do |dates|
          expect { post :create, params: invoice_params(**dates) }.not_to change(Payroll::Invoice, :count)
          expect(response).to have_http_status(:unprocessable_content)
        end
      end

      it "rejects an invoice with no attachment" do
        expect { post :create, params: invoice_params(file: []) }.not_to change(Payroll::Invoice, :count)

        expect(response).to have_http_status(:unprocessable_content)
      end

      it "takes several files and hands every one to the payment" do
        stub_balance(100_00)

        post :create, params: invoice_params(file: Array.new(3) { fixture_file_upload("receipt.png", "image/png") })

        invoice = Payroll::Invoice.sole
        expect(invoice.receipts.count).to eq(3)
        expect(invoice.payment.receipts.count).to eq(3)
      end

      it "rejects more files than an invoice can hold" do
        files = Array.new(Payroll::Invoice::MAX_FILES + 1) { fixture_file_upload("receipt.png", "image/png") }

        expect { post :create, params: invoice_params(file: files) }.not_to change(Payroll::Invoice, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(flash[:error]).to eq("An invoice can have up to 10 files.")
        expect(Receipt.count).to eq(0)
      end

      it "names the file that couldn't be attached, and creates nothing" do
        files = [fixture_file_upload("receipt.png", "image/png"), fixture_file_upload("attachment1.txt", "text/plain")]

        expect { post :create, params: invoice_params(file: files) }.not_to change(Payroll::Invoice, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(flash[:error]).to start_with("attachment1.txt couldn't be attached: ")
        expect(Receipt.count).to eq(0)
      end
    end

    context "as the contractor themselves" do
      before do
        create(:legal_entity_user, legal_entity:, user: organizer)
        create_session(organizer, verified: true)
      end

      # An organizer who is also the contractor must not be able to approve
      # their own pay by routing it through this endpoint.
      it "never auto-approves, even for a user who could otherwise review" do
        stub_balance(100_00)

        expect { post :create, params: invoice_params }.not_to change(Payment, :count)

        expect(Payroll::Invoice.sole).to be_submitted
      end
    end

    context "as a user with no permissions on the event" do
      before { create_session(create(:user), verified: true) }

      it "refuses to create the invoice" do
        expect { post :create, params: invoice_params }.not_to change(Payroll::Invoice, :count)
      end
    end

    context "as an organizer who isn't a manager" do
      before do
        member = create(:user)
        create(:organizer_position, event:, user: member, role: :member)
        create_session(member, verified: true)
        stub_balance(100_00)
      end

      it "can't upload and approve an invoice on the contractor's behalf" do
        expect { post :create, params: invoice_params }.not_to change(Payroll::Invoice, :count)
      end
    end
  end

  describe "GET #show" do
    render_views

    let(:invoice) { position.invoices.create!(name: "Engineering hours", amount_cents: 5_000_00, start_date: position.start_date, end_date: position.start_date) }
    let!(:receipt) do
      Receipt.create!(receiptable: invoice, user: organizer, file: fixture_file_upload("receipt.png", "image/png"), upload_method: :contractor_invoice,
                      data_extracted: true, extracted_total_amount_cents: 13_37)
    end

    context "as an organizer" do
      before { create_session(organizer, verified: true) }

      it "shows the amount being paid, not the amount extracted from its upload" do
        get :show, params: { id: invoice.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("$5,000.00")
        expect(response.body).to include("receipt.png")
        expect(response.body).not_to include("$13.37")
        expect(response.body).not_to include("Data extracted by HCB")
        expect(response.body).to include(approve_payroll_invoice_path(invoice))
      end

      it "hides review actions once the invoice is reviewed" do
        invoice.mark_rejected!(organizer)

        get :show, params: { id: invoice.hashid }

        expect(response.body).not_to include(approve_payroll_invoice_path(invoice))
      end

      it "shows who approved it and its payment" do
        stub_balance(100_000_00)
        invoice.approve(reviewed_by: organizer)

        get :show, params: { id: invoice.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Reviewed by")
        expect(response.body).to include(payment_path(invoice.reload.payment))
        expect(response.body).not_to include(approve_payroll_invoice_path(invoice))
      end

      it "shows an invoice that has no files" do
        receipt.destroy!

        get :show, params: { id: invoice.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("No files attached")
        expect(response.body).not_to include("submitted without")
        expect(response.body).to include(approve_payroll_invoice_path(invoice))
      end

      it "shows the period and rate" do
        get :show, params: { id: invoice.hashid }

        expect(response.body).to include(invoice.period_label)
        expect(response.body).to include(position.rate_suffix)
      end

      context "with versioning", versioning: true do
        let_it_be(:contractor) { create(:user, full_name: "Casey Contractor") }
        let(:invoice) do
          PaperTrail.request(whodunnit: contractor.id) do
            position.invoices.create!(name: "Engineering hours", amount_cents: 5_000_00, start_date: position.start_date, end_date: position.start_date)
          end
        end

        it "names who submitted it, even once their files are replaced or removed" do
          get :show, params: { id: invoice.hashid }
          expect(Nokogiri::HTML5(response.body).at_css(".details").text).to include("Submitted by").and include(contractor.initial_name)

          receipt.destroy!
          get :show, params: { id: invoice.hashid }
          expect(Nokogiri::HTML5(response.body).at_css(".details").text).to include("Submitted by").and include(contractor.initial_name)
        end
      end

      it "shows every file, oldest first, and says when one can't be previewed" do
        # CSVs are only previewable when libvips has Pango, which differs between machines
        allow(CsvPreview::ActiveStoragePreviewer).to receive(:accept?).and_return(false)
        # Only auditors can upload CSVs
        Receipt.create!(receiptable: invoice, user: create(:user, :make_auditor), upload_method: :contractor_invoice,
                        file: { io: StringIO.new("date,hours\n2026-01-01,8\n"), filename: "timesheet.csv", content_type: "text/csv" })

        get :show, params: { id: invoice.hashid }

        expect(response.body).to include("timesheet.csv")
        expect(response.body.index("receipt.png")).to be < response.body.index("timesheet.csv")
        expect(response.body).to include("No preview available for this file.")
      end

      it "offers to add and remove files until the invoice is reviewed" do
        get :show, params: { id: invoice.hashid }

        expect(response.body).to include("Add a file", 'value="payroll_invoice_page"', receipt_path(receipt, format: :html))
        expect(response.body).to include("Files added here are shared with #{ERB::Util.html_escape(payee.display_name)}")

        invoice.mark_rejected!(organizer)
        get :show, params: { id: invoice.hashid }

        expect(response.body).not_to include("Add a file")
        expect(response.body).not_to include(receipt_path(receipt, format: :html))
      end

      it "says so instead once the invoice holds as many files as it can" do
        stub_const("Payroll::Invoice::MAX_FILES", 1)

        get :show, params: { id: invoice.hashid }

        expect(response.body).to include("This invoice has 1 files, the most it can hold.")
        expect(response.body).not_to include("Add a file")
      end

      it "embeds PDFs so every page can be read" do
        receipt.file.blob.update!(content_type: "application/pdf")

        get :show, params: { id: invoice.hashid }

        expect(response.body).to match(/<iframe src="[^"]+#zoom=FitH"/)
      end

      it "shows the estimated fee until the invoice is rejected" do
        allow_any_instance_of(Payroll::Invoice).to receive(:estimated_fee_details).and_return({ amount_cents: 12_34, reason: "Wire fee" })

        get :show, params: { id: invoice.hashid }
        expect(response.body).to include("$12.34")

        invoice.mark_rejected!(organizer)
        get :show, params: { id: invoice.hashid }
        expect(response.body).not_to include("$12.34")
      end

      it "doesn't look invoices up by numeric id" do
        expect { get :show, params: { id: invoice.id } }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "as someone who can only read the organization" do
      before do
        reader = create(:user)
        create(:organizer_position, event:, user: reader, role: :reader)
        create_session(reader, verified: true)
      end

      it "shows the files without a way to add or remove one" do
        get :show, params: { id: invoice.hashid }

        expect(response.body).to include("receipt.png")
        expect(response.body).not_to include("Add a file")
        expect(response.body).not_to include(receipt_path(receipt, format: :html))
      end
    end

    context "as an organizer who is also the contractor" do
      before do
        create(:legal_entity_user, legal_entity:, user: organizer)
        create_session(organizer, verified: true)
      end

      it "shows the invoice without review actions" do
        get :show, params: { id: invoice.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(approve_payroll_invoice_path(invoice))
        expect(response.body).not_to include(reject_payroll_invoice_path(invoice))
      end
    end

    it "shows the organization's comments on the invoice" do
      create_session(organizer, verified: true)
      Comment.create!(commentable: invoice, user: organizer, content: "Hours look right, waiting on the dates")

      get :show, params: { id: invoice.hashid }

      expect(response.body).to include("Hours look right, waiting on the dates")
      expect(response.body).to include(payroll_invoice_comments_path(invoice))
    end

    it "is not visible to users outside the organization, including the contractor" do
      contractor = create(:user)
      create(:legal_entity_user, legal_entity:, user: contractor)

      [create(:user), contractor].each do |user|
        create_session(user, verified: true)

        get :show, params: { id: invoice.hashid }

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    it "sends signed-out visitors to sign in" do
      get :show, params: { id: invoice.hashid }

      expect(response).to have_http_status(:redirect)
      expect(response.location).to include("return_to=")
    end
  end

  describe "POST #approve" do
    let(:invoice) { position.invoices.create!(name: "Engineering hours", amount_cents: 50_00, currency: position.currency, start_date: position.start_date, end_date: position.start_date) }

    def approve!
      post :approve, params: { id: invoice.hashid }
    end

    context "as an organizer" do
      before { create_session(organizer, verified: true) }

      it "doesn't look invoices up by numeric id" do
        expect { post :approve, params: { id: invoice.id } }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "pays an invoice only once when approved twice" do
        stub_balance(100_00)

        expect { 2.times { approve! } }.to change(Payment, :count).by(1)
        expect(flash[:error]).to eq("This invoice has already been reviewed.")
        expect(response).to redirect_to(payroll_invoice_path(invoice))
      end

      it "leaves the invoice reviewable when the balance won't cover it" do
        stub_balance(10_00)

        expect { approve! }.not_to change(Payment, :count)
        expect(invoice.reload).to be_submitted
        expect(flash[:error]).to include("Your balance is $10.00")
        expect(response).to redirect_to(payroll_invoice_path(invoice))
      end
    end

    context "as an organizer who is also the contractor" do
      before do
        create(:legal_entity_user, legal_entity:, user: organizer)
        create_session(organizer, verified: true)
        stub_balance(100_00)
      end

      it "can't approve their own invoice" do
        expect { approve! }.not_to change(Payment, :count)
        expect(invoice.reload).to be_submitted
      end

      it "still can't once the position is no longer active" do
        invoice # submitted while the position was active
        position.update_column(:aasm_state, "terminated")

        expect { approve! }.not_to change(Payment, :count)
        expect(invoice.reload).to be_submitted
      end
    end

    context "as an organizer of a different organization" do
      let_it_be(:other_organizer) { create(:user) }
      let_it_be(:other_event) { create(:event, organizers: [other_organizer]) }

      before { create_session(other_organizer, verified: true) }

      it "can't approve the invoice, even when their own event is passed" do
        stub_balance(100_00)

        expect { post :approve, params: { event_id: other_event.slug, id: invoice.hashid } }.not_to change(Payment, :count)
        expect(invoice.reload).to be_submitted
      end

      it "can't reject the invoice" do
        post :reject, params: { id: invoice.hashid }

        expect(invoice.reload).to be_submitted
      end
    end
  end

  describe "POST #reject" do
    before { create_session(organizer, verified: true) }

    # Invoices created before amounts had to be positive must still be reviewable.
    it "rejects a legacy invoice with a non-positive amount" do
      invoice = position.invoices.create!(name: "Engineering hours", amount_cents: 50_00, currency: position.currency, start_date: position.start_date, end_date: position.start_date)
      invoice.update_column(:amount_cents, 0)

      post :reject, params: { id: invoice.hashid }

      expect(invoice.reload).to be_rejected
      expect(invoice.reviewed_by).to eq(organizer)
      expect(response).to redirect_to(payroll_invoice_path(invoice))
    end
  end

  describe "POST #cancel" do
    let_it_be(:contractor) { create(:user) }
    let(:invoice) { position.invoices.create!(name: "Engineering hours", amount_cents: 50_00, currency: position.currency, start_date: position.start_date, end_date: position.start_date) }

    before { create(:legal_entity_user, legal_entity:, user: contractor) }

    context "as the contractor" do
      before { create_session(contractor, verified: true) }

      it "cancels a pending invoice and returns to the pay page" do
        post :cancel, params: { id: invoice.hashid }

        expect(invoice.reload).to be_canceled
        expect(flash[:success]).to eq("Invoice canceled.")
        expect(response).to redirect_to(my_pay_path)
      end

      it "can't cancel an invoice that was already approved" do
        stub_balance(100_00)
        invoice.approve(reviewed_by: organizer)

        post :cancel, params: { id: invoice.hashid }

        expect(invoice.reload).to be_approved
        expect(flash[:error]).to eq("This invoice has already been approved by #{event.name} and can no longer be canceled.")
      end

      it "says so when the invoice was already canceled" do
        invoice.cancel

        post :cancel, params: { id: invoice.hashid }

        expect(flash[:error]).to eq("This invoice has already been canceled.")
      end
    end

    context "as an organizer" do
      before { create_session(organizer, verified: true) }

      it "can't cancel the contractor's invoice" do
        post :cancel, params: { id: invoice.hashid }

        expect(invoice.reload).to be_submitted
      end

      it "can't approve or reject an invoice the contractor canceled" do
        stub_balance(100_00)
        invoice.cancel

        expect { post :approve, params: { id: invoice.hashid } }.not_to change(Payment, :count)
        expect(flash[:error]).to eq("This invoice was canceled by the contractor.")

        post :reject, params: { id: invoice.hashid }
        expect(invoice.reload).to be_canceled
        expect(invoice.reviewed_by).to be_nil
        expect(flash[:error]).to eq("This invoice was canceled by the contractor.")
      end
    end
  end
end
