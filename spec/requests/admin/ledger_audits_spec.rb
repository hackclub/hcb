# frozen_string_literal: true

require "rails_helper"

# The audits table opens an audit in a popover (PopoverHelper#ledger_audit_popover_data),
# whose frame walks through the audit's pending tasks one after another.
RSpec.describe "Admin ledger audit walk-through", type: :request do
  include ActionView::RecordIdentifier

  let_it_be(:admin) { create(:user, :make_admin) }
  let(:audit) { Admin::LedgerAudit.create!(start: Time.current.beginning_of_week) }
  # HcbCode maps its organization from its transactions after create, so set it afterwards.
  let_it_be(:hcb_code) { create(:hcb_code).tap { |code| code.update_column(:event_id, create(:event).id) } }
  let(:frame) { { "Turbo-Frame" => dom_id(audit) } }
  let(:page) { Nokogiri::HTML(response.body) }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
  end

  describe "GET /admin/ledger_audits/:id" do
    it "goes to the next pending task" do
      Admin::LedgerAudit::Task.create!(hcb_code: create(:hcb_code), admin_ledger_audit: audit, status: "reviewed")
      pending_task = Admin::LedgerAudit::Task.create!(hcb_code:, admin_ledger_audit: audit)

      get admin_ledger_audit_path(audit), headers: frame

      expect(response).to redirect_to(admin_ledger_audits_task_path(pending_task))
    end

    it "ends on the blankslate, as just the frame, inside the popover" do
      get admin_ledger_audit_path(audit), headers: frame

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<html")
      expect(page.at_css("turbo-frame##{dom_id(audit)}")).to be_present
      expect(response.body).to include("No more checks to perform")
    end

    it "ends on the blankslate in the admin shell as a page" do
      get admin_ledger_audit_path(audit)

      expect(response).to have_http_status(:ok)
      expect(page.at_css("main.admin-app")).to be_present
      expect(response.body).to include("No more checks to perform")
    end
  end

  describe "GET /admin/ledger_audits/tasks/:id" do
    let!(:task) { Admin::LedgerAudit::Task.create!(hcb_code:, admin_ledger_audit: audit) }

    it "renders the task in the audit's frame, reviewing into the same frame, inside the popover" do
      get admin_ledger_audits_task_path(task), headers: frame

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<html")
      expect(page.at_css("turbo-frame##{dom_id(audit)} .ledger-audit-task")).to be_present
      expect(page.at_css("a[href='#{admin_ledger_audits_task_reviewed_path(task)}']")["data-turbo-frame"]).to eq(dom_id(audit))
      expect(page.at_css("a[href='#{admin_ledger_audits_task_flagged_path(task)}']")["data-turbo-frame"]).to eq(dom_id(audit))
    end

    it "renders the task in the admin shell as a page, reviewing at the top level" do
      get admin_ledger_audits_task_path(task)

      expect(response).to have_http_status(:ok)
      expect(page.at_css("main.admin-app")).to be_present
      expect(page.at_css("a[href='#{admin_ledger_audits_task_reviewed_path(task)}']")["data-turbo-frame"]).to be_nil
    end
  end

  describe "reviewing a task" do
    %w[reviewed flagged].each do |status|
      describe "POST /admin/ledger_audits/tasks/:id/#{status}" do
        let(:review_path) { public_send(:"admin_ledger_audits_task_#{status}_path", task) }

        context "when the task is pending" do
          let!(:task) { Admin::LedgerAudit::Task.create!(hcb_code:, admin_ledger_audit: audit) }

          it "goes back to the audit for its next task" do
            post review_path, headers: frame

            expect(response).to redirect_to(admin_ledger_audit_path(audit))
            expect(task.reload.status).to eq(status)
          end
        end

        context "when the task was already reviewed" do
          let!(:task) { Admin::LedgerAudit::Task.create!(hcb_code:, admin_ledger_audit: audit, status: "reviewed", reviewer: admin) }

          it "goes back into the audit inside the popover" do
            post review_path, headers: frame

            expect(response).to redirect_to(admin_ledger_audit_path(audit))
            expect(task.reload.status).to eq(status)
          end

          it "goes to the flagged list as a page" do
            post review_path

            expect(response).to redirect_to(admin_ledger_audits_tasks_path)
            expect(task.reload.status).to eq(status)
          end
        end
      end
    end
  end
end
