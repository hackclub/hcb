# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Receipts", type: :request do
  def sign_in_with(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(session)
  end

  def upload_receipt(user)
    ReceiptService::Create.new(uploader: user, attachments: [fixture_file_upload("receipt.png", "image/png")], upload_method: "receipt_center").run!.first
  end

  describe "GET /receipts/:id/reimbursement_form" do
    it "renders the create-report form for a receipt in the user's Receipt Bin" do
      user = create(:user)
      create(:event, organizers: [user])
      receipt = upload_receipt(user)
      sign_in_with(user)

      get reimbursement_form_receipt_path(receipt)

      expect(response).to have_http_status(:ok)
      frame = Nokogiri::HTML5(response.body).at_css("turbo-frame#create_report_#{receipt.id}")
      expect(frame.at_css("input[name='reimbursement_report[receipt_id]']")["value"]).to eq(receipt.id.to_s)
    end

    it "is not found for another user's receipt" do
      receipt = upload_receipt(create(:user))
      sign_in_with(create(:user))

      get reimbursement_form_receipt_path(receipt)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "receipts on a submitted reimbursement report" do
    it "can't be deleted, moved to the Receipt Bin, or added to by the report's creator" do
      expense = create(:reimbursement_expense)
      creator = expense.report.user
      receipt = upload_receipt(creator)
      receipt.update!(receiptable: expense)
      replacement = upload_receipt(creator)
      expense.report.update!(aasm_state: "submitted")
      sign_in_with(creator)

      delete receipt_path(receipt)
      post reverse_receipt_path(receipt)
      post link_receipts_path, params: { receipt_id: replacement.id, receiptable_type: "Reimbursement::Expense", receiptable_id: expense.id }
      post receipts_path, params: { receiptable_type: "Reimbursement::Expense", receiptable_id: expense.id, upload_method: "expense_report", file: [fixture_file_upload("receipt.png", "image/png")] }

      expect(expense.receipts.reload).to contain_exactly(receipt)
      expect(replacement.reload.receiptable).to be_nil
    end
  end

  describe "receipt details" do
    def upload_method_row
      Nokogiri::HTML5(response.body).css(".details > .admin-tools").find { |row| row.text.include?("Upload method") }
    end

    it "shows admins how the receipt was uploaded" do
      admin = create(:user, :make_admin)
      upload_receipt(admin)
      sign_in_with(admin)

      get my_inbox_path

      expect(upload_method_row.text.squish).to eq("Upload method receipt_center")
    end

    it "hides the upload method from everyone else" do
      user = create(:user)
      upload_receipt(user)
      sign_in_with(user)

      get my_inbox_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Upload method")
    end
  end

  describe "files on a contractor's invoice" do
    let(:event) { create(:event) }
    let(:legal_entity) { create(:legal_entity) }
    let(:position) { create(:payroll_position, payee: create(:payee, event:, legal_entity:), aasm_state: :onboarded) }
    let(:invoice) { position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date) }
    let(:contractor) { create(:legal_entity_user, legal_entity:, user: create(:user)).user }
    let(:member) { create(:organizer_position, event:, role: :member).user }

    def add_files(count, upload_method:, **params)
      files = Array.new(count) { fixture_file_upload("receipt.png", "image/png") }
      post receipts_path, params: { receiptable_type: "Payroll::Invoice", receiptable_id: invoice.id, upload_method:, file: files, **params }
    end

    it "lets the contractor add files from My Pay until the invoice is reviewed" do
      sign_in_with(contractor)

      add_files(2, upload_method: "contractor_invoice", redirect_url: my_pay_path)

      expect(response).to redirect_to(my_pay_path)
      expect(invoice.receipts.pluck(:user_id, :upload_method)).to eq([[contractor.id, "contractor_invoice"]] * 2)

      invoice.update_columns(aasm_state: "approved")
      expect { add_files(1, upload_method: "contractor_invoice", redirect_url: my_pay_path) }.not_to change(Receipt, :count)
      expect(flash[:error]).to be_present
    end

    it "lets a member of the organization add and remove files until the invoice is reviewed" do
      sign_in_with(member)

      # Dropping a file on the invoice's page is its own upload method
      add_files(1, upload_method: "payroll_invoice_page")
      add_files(1, upload_method: "payroll_invoice_page_drag_and_drop")
      expect(invoice.receipts.pluck(:upload_method)).to contain_exactly("payroll_invoice_page", "payroll_invoice_page_drag_and_drop")

      delete receipt_path(invoice.receipts.first, format: :html)
      expect(invoice.receipts.count).to eq(1)

      invoice.update_columns(aasm_state: "approved")
      delete receipt_path(invoice.receipts.first, format: :html)
      add_files(1, upload_method: "payroll_invoice_page")
      expect(invoice.receipts.count).to eq(1)
    end

    it "refuses someone with nothing to do with the invoice" do
      sign_in_with(create(:user))

      expect { add_files(1, upload_method: "contractor_invoice") }.not_to change(Receipt, :count)
    end

    it "stops at the most files an invoice can hold" do
      stub_const("Payroll::Invoice::MAX_FILES", 2)
      sign_in_with(contractor)

      add_files(3, upload_method: "contractor_invoice", redirect_url: my_pay_path)

      expect(invoice.receipts.count).to eq(2)
      expect(flash[:error]).to be_present
    end
  end
end
