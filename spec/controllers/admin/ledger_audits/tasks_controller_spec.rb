# frozen_string_literal: true

require "rails_helper"

RSpec.describe Admin::LedgerAudits::TasksController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }
  # HcbCode maps its organization from its transactions after create, so set it afterwards.
  let_it_be(:hcb_code) { create(:hcb_code).tap { |code| code.update_column(:event_id, create(:event).id) } }
  let(:page) { Nokogiri::HTML(response.body) }

  before { create_session(admin, verified: true) }

  # Flagged by hand from a transaction (#create), so it belongs to no audit.
  context "with a task that has no audit" do
    let!(:task) { Admin::LedgerAudit::Task.create!(hcb_code:, status: "flagged", reviewer: admin) }

    [false, true].each do |flag|
      context(flag ? "with the sidebar flag" : "without the sidebar flag") do
        before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) if flag }

        [false, true].each do |framed|
          context(framed ? "in a Turbo Frame" : "as a page") do
            before { request.headers["Turbo-Frame"] = "admin_ledger_audit_task_#{task.id}" if framed }

            it "shows it" do
              get :show, params: { id: task.id }

              expect(response).to have_http_status(:ok)
              expect(page.at_css("turbo-frame#admin_ledger_audit_task_#{task.id}")).to be_present if flag
            end

            it "goes back to the flagged list once reviewed" do
              post :reviewed, params: { task_id: task.id }

              expect(response).to redirect_to(admin_ledger_audits_tasks_path)
              expect(task.reload.status).to eq("reviewed")
            end

            it "goes back to the flagged list once flagged" do
              post :flagged, params: { task_id: task.id }

              expect(response).to redirect_to(admin_ledger_audits_tasks_path)
              expect(task.reload.status).to eq("flagged")
            end
          end
        end
      end
    end
  end

  context "with a pending task in an audit" do
    let(:audit) { Admin::LedgerAudit.create!(start: Time.current.beginning_of_week) }
    let!(:task) { Admin::LedgerAudit::Task.create!(hcb_code:, admin_ledger_audit: audit) }

    it "goes back to the audit for its next task" do
      post :reviewed, params: { task_id: task.id }

      expect(response).to redirect_to(admin_ledger_audit_path(audit))
    end
  end
end
