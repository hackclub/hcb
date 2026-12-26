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

    it "pages newest first with limit and after" do
      newer = create(:reimbursement_report, user: reimbursee)
      sign_in(reimbursee)

      get(:index, params: { limit: 1 }, as: :json)

      expect(response.parsed_body).to include("total_count" => 2, "has_more" => true)
      expect(response.parsed_body["data"].map { |r| r["id"] }).to eq([newer.public_id])

      get(:index, params: { limit: 1, after: newer.public_id }, as: :json)

      expect(response.parsed_body).to include("total_count" => 2, "has_more" => false)
      expect(response.parsed_body["data"].map { |r| r["id"] }).to eq([report.public_id])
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

  describe "#index (organization)" do
    let(:event) { create(:event) }
    let(:organizer) { create(:user) }
    let!(:report) { create(:reimbursement_report, event:, inviter: organizer) }

    before { create(:organizer_position, user: organizer, event:) }

    it "lists the organization's reports for one of its organizers" do
      sign_in(organizer)

      get(:index, params: { organization_id: event.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("total_count" => 1, "has_more" => false)
      expect(response.parsed_body["data"].map { |r| r["id"] }).to contain_exactly(report.public_id)
    end

    it "refuses someone who isn't on the organization" do
      sign_in(create(:user))

      get(:index, params: { organization_id: event.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "#create" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }

    it "creates a report for the current user, with them as its inviter when they're on the team" do
      create(:organizer_position, user:, event:)
      sign_in(user)

      post(:create, params: { reimbursement_report: { organization_id: event.public_id, name: "Hackathon snacks" } }, as: :json)

      expect(response).to have_http_status(:created), response.body
      expect(Reimbursement::Report.sole).to have_attributes(user:, event:, inviter: user, name: "Hackathon snacks")
      expect(response.parsed_body).to include("object" => "reimbursement_report", "status" => "draft")
    end

    it "refuses someone outside an organization with no public reimbursement page" do
      sign_in(user)

      post(:create, params: { reimbursement_report: { organization_id: event.public_id } }, as: :json)

      expect(response).to have_http_status(:forbidden)
      expect(Reimbursement::Report.count).to eq(0)
    end
  end

  describe "#destroy" do
    it "lets the reimbursee delete their draft" do
      reimbursee = create(:user)
      report = create(:reimbursement_report, user: reimbursee)
      sign_in(reimbursee)

      delete(:destroy, params: { id: report.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(Reimbursement::Report.find_by(id: report.id)).to be_nil
    end

    it "refuses someone unrelated to the report" do
      report = create(:reimbursement_report)
      sign_in(create(:user))

      delete(:destroy, params: { id: report.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
      expect(Reimbursement::Report.find_by(id: report.id)).to eq(report)
    end
  end

  describe "#draft" do
    it "lets a manager send a submitted report back to draft" do
      manager = create(:user)
      report = create(:reimbursement_report, aasm_state: :submitted)
      create(:organizer_position, user: manager, event: report.event, role: :manager)
      sign_in(manager)

      post(:draft, params: { id: report.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(report.reload).to be_draft
    end

    it "answers in the standard error shape for a report that's already a draft" do
      reimbursee = create(:user)
      report = create(:reimbursement_report, user: reimbursee)
      sign_in(reimbursee)

      post(:draft, params: { id: report.public_id }, as: :json)

      expect(response).to have_http_status(:bad_request), response.body
      expect(response.parsed_body).to include("error" => "invalid_operation")
    end
  end

  describe "#show" do
    it "doesn't expand the organization for a reimbursee who can't read it" do
      reimbursee = create(:user)
      report = create(:reimbursement_report, user: reimbursee)
      sign_in(reimbursee)

      get(:show, params: { id: report.public_id, expand: "organization,balance_cents,users" }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("organization_id" => report.event.public_id)
      expect(response.parsed_body).not_to have_key("organization")
    end

    it "expands the organization for one of its organizers" do
      organizer = create(:user)
      report = create(:reimbursement_report)
      create(:organizer_position, user: organizer, event: report.event)
      sign_in(organizer)

      get(:show, params: { id: report.public_id, expand: "organization" }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body.dig("organization", "id")).to eq(report.event.public_id)
    end
  end

  describe "#update (reviewer)" do
    it "doesn't let the reimbursee clear the reviewer with a null" do
      reviewer = create(:user)
      event = create(:event)
      create(:organizer_position, user: reviewer, event:, role: :manager)
      reimbursee = create(:user)
      report = create(:reimbursement_report, user: reimbursee, event:, reviewer:)
      sign_in(reimbursee)

      patch(:update, params: { id: report.public_id, reimbursement_report: { reviewer_id: nil } }, as: :json)

      expect(response).to have_http_status(:forbidden), response.body
      expect(report.reload.reviewer).to eq(reviewer)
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
