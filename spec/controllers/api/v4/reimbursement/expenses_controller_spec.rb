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
    it "refuses to turn an expense into a fee" do
      expense = create(:reimbursement_expense, report:)

      patch(:update, params: { id: expense.public_id, reimbursement_expense: { expense_type: "fee" } }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(expense.reload.type).to eq("Reimbursement::Expense")
    end
  end
end
