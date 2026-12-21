# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::Reimbursement::ReportsController do
  render_views

  def sign_in(user, scopes: "")
    token = create(:api_token, user:, scopes:)
    request.headers["Authorization"] = "Bearer #{token.token}"
  end

  describe "#index" do
    let(:reimbursee) { create(:user) }
    let!(:report) { create(:reimbursement_report, user: reimbursee) }

    it "lists the current user's own reports" do
      sign_in(reimbursee)

      get(:index, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["data"].map { |r| r["id"] }).to contain_exactly(report.public_id)
    end

    it "refuses another user's reports to an admin whose token has no admin scope" do
      sign_in(create(:user, access_level: :admin))

      get(:index, params: { user_id: reimbursee.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
    end

    it "lists another user's reports for an admin whose token carries admin:read" do
      sign_in(create(:user, access_level: :admin), scopes: "admin:read")

      get(:index, params: { user_id: reimbursee.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["data"].map { |r| r["id"] }).to contain_exactly(report.public_id)
    end

    it "refuses another user's reports to a regular user" do
      sign_in(create(:user))

      get(:index, params: { user_id: reimbursee.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "#update" do
    it "resets expense approvals when the report moves to another organization" do
      manager = create(:user)
      source = create(:event)
      destination = create(:event)
      create(:organizer_position, user: manager, event: source, role: :manager)
      create(:organizer_position, user: manager, event: destination, role: :manager)
      report = create(:reimbursement_report, event: source)
      expense = create(:reimbursement_expense, report:, aasm_state: :approved)
      sign_in(manager)

      patch(:update, params: { id: report.public_id, reimbursement_report: { organization_id: destination.public_id } }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(report.reload.event).to eq(destination)
      expect(expense.reload).to be_pending
    end
  end

  describe "#submit" do
    it "answers in the standard error shape when the report can't be submitted" do
      user = create(:user)
      report = create(:reimbursement_report, user:)
      sign_in(user)

      post(:submit, params: { id: report.public_id }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(response.parsed_body).to include("error" => "invalid_operation", "messages" => be_an(Array))
      expect(report.reload).to be_draft
    end
  end
end
