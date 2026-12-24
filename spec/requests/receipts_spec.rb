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
      post link_receipts_path, params: { receipt_ids: [replacement.id], receiptable_type: "Reimbursement::Expense", receiptable_id: expense.id }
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
end
