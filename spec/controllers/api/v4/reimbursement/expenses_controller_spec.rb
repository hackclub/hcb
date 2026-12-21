# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::Reimbursement::ExpensesController do
  render_views

  let(:user) { create(:user) }
  let(:report) { create(:reimbursement_report, user:) }

  before do
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.token}"
  end

  describe "#index" do
    it "lists the report's expenses in order" do
      first = create(:reimbursement_expense, report:)
      second = create(:reimbursement_expense, report:)

      get(:index, params: { report_id: report.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["data"].map { |e| e["id"] }).to eq([first.public_id, second.public_id])
    end

    it "pages through them with limit and after" do
      first = create(:reimbursement_expense, report:)
      second = create(:reimbursement_expense, report:)
      third = create(:reimbursement_expense, report:)

      get(:index, params: { report_id: report.public_id, limit: 1, after: first.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("total_count" => 3, "has_more" => true)
      expect(response.parsed_body["data"].map { |e| e["id"] }).to eq([second.public_id])

      get(:index, params: { report_id: report.public_id, after: second.public_id }, as: :json)

      expect(response.parsed_body).to include("total_count" => 3, "has_more" => false)
      expect(response.parsed_body["data"].map { |e| e["id"] }).to eq([third.public_id])
    end

    it "refuses a cursor from another report" do
      create(:reimbursement_expense, report:)
      stranger = create(:reimbursement_expense)

      get(:index, params: { report_id: report.public_id, after: stranger.public_id }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
    end

    it "refuses someone who can't see the report" do
      other_report = create(:reimbursement_report)

      get(:index, params: { report_id: other_report.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "#destroy" do
    it "deletes an expense on a draft report" do
      expense = create(:reimbursement_expense, report:)

      delete(:destroy, params: { id: expense.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(report.expenses.reload).to be_empty
    end

    it "refuses once the report is no longer a draft" do
      submitted = create(:reimbursement_report, user:, aasm_state: :submitted)
      expense = create(:reimbursement_expense, report: submitted)

      delete(:destroy, params: { id: expense.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
      expect(submitted.expenses.reload).to contain_exactly(expense)
    end
  end

  describe "#show" do
    it "renders the expense with its category" do
      expense = create(:reimbursement_expense, report:, transaction_category_slug: "travel")

      get(:show, params: { id: expense.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("id" => expense.public_id, "category" => "travel", "expense_type" => "standard", "amount_cents" => 1000)
    end
  end

  describe "#create" do
    it "creates a standard expense with a category" do
      post(:create, params: { report_id: report.public_id, reimbursement_expense: { memo: "Pizza", value: "12.50", category: "travel" } }, as: :json)

      expect(response).to have_http_status(:created), response.body
      expect(report.expenses.sole).to have_attributes(type: "Reimbursement::Expense", memo: "Pizza", amount_cents: 1250, transaction_category_slug: "travel")
    end

    it "creates a mileage expense categorized as travel" do
      post(:create, params: { report_id: report.public_id, reimbursement_expense: { expense_type: "mileage", value: "10" } }, as: :json)

      expect(response).to have_http_status(:created), response.body
      expect(report.expenses.sole).to have_attributes(type: "Reimbursement::Expense::Mileage", transaction_category_slug: "travel")
      expect(response.parsed_body).to include("object" => "reimbursement_expense", "expense_type" => "mileage")
    end

    it "attaches an uploaded receipt to the new expense" do
      post(:create, params: {
             report_id: report.public_id,
             receipt: fixture_file_upload("receipt.png", "image/png"),
             reimbursement_expense: { value: "10" },
             format: :json
           })

      expect(response).to have_http_status(:created), response.body
      expect(Receipt.sole).to have_attributes(user:, receiptable: report.expenses.sole, upload_method: "api")
    end

    it "refuses a restricted token without receipts:write to attach a receipt, without creating the expense" do
      token = create(:api_token, user:, scopes: "restricted reimbursements:write")
      request.headers["Authorization"] = "Bearer #{token.token}"

      post(:create, params: {
             report_id: report.public_id,
             receipt: fixture_file_upload("receipt.png", "image/png"),
             reimbursement_expense: { value: "10" },
             format: :json
           })

      expect(response).to have_http_status(:forbidden)
      expect(report.expenses).to be_empty
    end

    it "refuses a value that isn't a finite number" do
      post(:create, params: { report_id: report.public_id, reimbursement_expense: { value: "Infinity" } }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(report.expenses).to be_empty
    end

    it "refuses a receipt that isn't a file upload, without creating the expense" do
      post(:create, params: { report_id: report.public_id, receipt: "not-a-file", reimbursement_expense: { value: "10" } }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(report.expenses).to be_empty
    end

    it "refuses to create a fee" do
      post(:create, params: { report_id: report.public_id, reimbursement_expense: { expense_type: "fee", value: "10" } }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(report.expenses).to be_empty
    end

    it "ignores a raw STI type" do
      post(:create, params: { report_id: report.public_id, reimbursement_expense: { type: "Reimbursement::Expense::Fee", value: "10" } }, as: :json)

      expect(response).to have_http_status(:created), response.body
      expect(report.expenses.sole.type).to eq("Reimbursement::Expense")
    end
  end

  describe "#update" do
    it "recomputes the amount at the mileage rate when an expense becomes mileage" do
      expense = create(:reimbursement_expense, report:)

      patch(:update, params: { id: expense.public_id, reimbursement_expense: { expense_type: "mileage", value: "10" } }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      mileage = Reimbursement::Expense.find(expense.id)
      expect(mileage).to be_a(Reimbursement::Expense::Mileage)
      expect(mileage.amount_cents).to eq((mileage.rate * 10).round)
      expect(response.parsed_body).to include("expense_type" => "mileage", "amount_cents" => mileage.amount_cents)
    end

    it "refuses to turn an expense into a fee" do
      expense = create(:reimbursement_expense, report:)

      patch(:update, params: { id: expense.public_id, reimbursement_expense: { expense_type: "fee" } }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(expense.reload.type).to eq("Reimbursement::Expense")
    end
  end
end
