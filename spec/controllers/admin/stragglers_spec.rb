# frozen_string_literal: true

require "rails_helper"

# Smaller admin screens: each titles the page once, through the layout, and
# keeps posting to the same endpoints.
#
# See spec/support/admin_form_contract_helpers.rb.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminFormContractHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  def render_ok
    yield
    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_present
    form_contracts.map { |method, action, _| [method, action] }
  end

  describe "#transaction" do
    let_it_be(:canonical_transaction) { create(:canonical_transaction, memo: "WISE INC 1234", transaction_source: create(:raw_csv_transaction)) }

    it "posts the mapping forms" do
      forms = render_ok { get :transaction, params: { id: canonical_transaction.id } }

      expect(forms).to include(
        ["post", set_event_path(canonical_transaction)],
        ["post", set_wise_transfer_path(canonical_transaction)]
      )
      expect_one_page_heading("Transaction #{canonical_transaction.id}")
    end
  end

  describe "#google_workspace_process" do
    {
      "creating"           => [:google_workspace_approve_admin_path],
      "configuring"        => [],
      "verifying"          => [:google_workspace_verify_admin_path, :google_workspace_approve_admin_path],
      "verification_error" => [],
      "verified"           => [],
    }.each do |state, state_actions|
      it "renders the #{state} screen" do
        g_suite = create(:g_suite, aasm_state: state, verification_key: "abc123")

        forms = render_ok { get :google_workspace_process, params: { id: g_suite.id } }

        expected = [
          *state_actions.map { |helper| ["post", send(helper, g_suite)] },
          ["post", google_workspace_update_admin_path(g_suite)],
          ["post", google_workspace_toggle_revocation_immunity_admin_path(g_suite)],
          ["post", g_suite_revocations_path(g_suite)],
        ]
        expect(forms).to include(*expected)
        expect_one_page_heading("Google Workspace ##{g_suite.id}")
      end
    end

    it "offers to cancel the revocation or delete while a revocation is pending" do
      g_suite = create(:g_suite, aasm_state: "verified")
      revocation = GSuite::Revocation.new(g_suite:, reason: :other, other_reason: "testing", scheduled_at: 2.weeks.from_now)
      revocation.save!(validate: false)

      get :google_workspace_process, params: { id: g_suite.id }
      deletes = page.css("#main a[data-turbo-method=delete]").map { |a| a["href"] }

      expect(deletes).to contain_exactly(
        g_suite_revocation_path(g_suite),
        g_suite_path(g_suite, event_id: g_suite.event.slug)
      )
    end
  end

  describe "#hq_receipts" do
    it "titles the page once" do
      get :hq_receipts

      expect(response).to have_http_status(:ok)
      expect_one_page_heading("Receipts for HQ employees")
      expect(page.css("#main [style]")).to be_empty
    end
  end

  describe "#users" do
    it "shades auditors without inline styles" do
      create(:user, access_level: :auditor)
      get :users

      expect(response).to have_http_status(:ok)
      expect(page.css("#main tr[style]")).to be_empty
      expect(page.css("#main tr.shade-orange")).to be_present
    end
  end
end

RSpec.describe Admin::EventGroupsController, type: :controller do
  include SessionSupport
  include AdminFormContractHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  it "titles the statement of activity once" do
    group = Event::Group.create!(name: "Scrapyard", user: admin)
    get :statement_of_activity, params: { id: group.id }

    expect(response).to have_http_status(:ok)
    expect(page.css("#main h2").map { |h| h.text.squish }).to include("Statement of activity")
    expect(page.css("#main h1")).to be_empty
  end

  it "picks the statement's dates with one date range picker" do
    group = Event::Group.create!(name: "Scrapyard", user: admin)
    get :statement_of_activity, params: { id: group.id, start: "2026-01-01", end: "2026-03-31" }

    picker = page.at_css("#main form [data-controller='date-range-picker']")
    expect(picker["data-date-range-picker-initial-start-value"]).to eq("2026-01-01")
    expect(picker["data-date-range-picker-initial-end-value"]).to eq("2026-03-31")
    expect(picker["data-date-range-picker-name-start-value"]).to eq("start")
    expect(page.css("#main input[type=date]")).to be_empty
  end
end

RSpec.describe DocumentsController, type: :controller do
  include SessionSupport
  include AdminFormContractHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  it "uploads shared documents with the drop zone form inside the admin shell" do
    get :new

    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_present
    expect(page.at_css("[data-controller~='new-document'] input[type=file][name='document[file]']")).to be_present
    expect(form_fields("post", documents_path)).to include("document[file]", "document[name]", "document[category]", "document[event_id]")
  end

  it "serves the drop zone form into the common documents modal's frame" do
    get :common_index

    expect(page.at_css("a[href='#{new_document_path}'][data-modal='document_form_modal']")).to be_present
    expect(page.at_css("turbo-frame#document_form[src='#{new_document_path}']")).to be_present

    request.headers["Turbo-Frame"] = "document_form"
    get :new

    expect(response).to have_http_status(:ok)
    frame = page.at_css("turbo-frame#document_form")
    expect(frame.at_css("form[action='#{documents_path}'] input[type=file][name='document[file]']")).to be_present
    expect(frame.at_css("button[data-action='new-document#remove']").text).to eq("Remove")
    expect(frame.text).to include("Up to 25 MB")
    expect(frame.at_css("a[data-modal-close]", text: "Cancel")["href"]).to eq(common_documents_path)
  end

  describe "a shared document's own pages" do
    let(:document) do
      Document.create!(name: "Fiscal sponsorship agreement", user: admin,
                       file: Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/receipt.png"), "image/png"))
    end

    it "shows, edits and re-renders a failed update inside the admin shell" do
      get :show, params: { id: document.slug }
      expect(response).to have_http_status(:ok)
      expect(page.at_css("main.admin-app")).to be_present
      %w[Download Edit Archive Destroy].each { |action| expect(page.at_css("a.btn", text: action)).to be_present }

      get :edit, params: { id: document.slug }
      expect(response).to have_http_status(:ok)
      expect(page.at_css("main.admin-app")).to be_present
      expect(page.at_css("input[type=file][name='document[file]']")["required"]).to be_nil

      patch :update, params: { id: document.slug, document: { name: "" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("main.admin-app")).to be_present
    end
  end

  it "keeps an organization's new document page out of the admin shell" do
    event = create(:event)
    get :new, params: { event_id: event.slug }

    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_nil
  end
end
