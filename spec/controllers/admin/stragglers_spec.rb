# frozen_string_literal: true

require "rails_helper"

# Admin screens that were carried into the sidebar redesign without being
# restyled. Their `+sidebar` templates must submit exactly what the originals
# do, and title the page once, through the layout.
#
# See spec/support/admin_ui_parity_helpers.rb.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  describe "#transaction" do
    let_it_be(:canonical_transaction) { create(:canonical_transaction, memo: "WISE INC 1234", transaction_source: create(:raw_csv_transaction)) }

    it "submits the same mapping forms in both layouts" do
      before, after = contracts_in_both_layouts(admin) { get :transaction, params: { id: canonical_transaction.id } }

      expect(after).to match_array(before)
      expect_one_page_heading("Transaction #{canonical_transaction.id}")
    end
  end

  describe "#google_workspace_process" do
    %w[creating configuring verifying verification_error verified].each do |state|
      it "submits the same forms in both layouts while #{state}" do
        g_suite = create(:g_suite, aasm_state: state, verification_key: "abc123")

        before, after = contracts_in_both_layouts(admin) { get :google_workspace_process, params: { id: g_suite.id } }

        expect(after).to match_array(before)
        expect_one_page_heading("Google Workspace ##{g_suite.id}")
      end
    end

    it "offers the same revocation actions in both layouts while a revocation is pending" do
      g_suite = create(:g_suite, aasm_state: "verified")
      GSuite::Revocation.new(g_suite:, reason: :other, other_reason: "testing", scheduled_at: 2.weeks.from_now).save!(validate: false)

      delete_links = -> { page.css("#main a[data-turbo-method=delete]").map { |a| a["href"] }.sort }
      before, after = contracts_in_both_layouts(admin, contract: delete_links) { get :google_workspace_process, params: { id: g_suite.id } }

      expect(after).to eq(before)
      expect(after.size).to eq(2)
    end
  end

  describe "#hq_receipts" do
    it "titles the page once" do
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      get :hq_receipts

      expect(response).to have_http_status(:ok)
      expect_one_page_heading("Receipts for HQ employees")
      expect(page.css("#main [style]")).to be_empty
    end
  end

  describe "#users" do
    it "shades auditors without inline styles" do
      create(:user, access_level: :auditor)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      get :users

      expect(response).to have_http_status(:ok)
      expect(page.css("#main tr[style]")).to be_empty
      expect(page.css("#main tr.shade-orange")).to be_present
    end
  end
end

RSpec.describe Admin::EventGroupsController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    create_session(admin, verified: true)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
  end

  it "titles the statement of activity once" do
    group = Event::Group.create!(name: "Scrapyard", user: admin)
    get :statement_of_activity, params: { id: group.id }

    expect(response).to have_http_status(:ok)
    expect_one_page_heading("Statement of activity")
  end

  it "loads a category's transactions in a frame, not with the statement" do
    group = Event::Group.create!(name: "Scrapyard", user: admin)
    event = create(:event)
    group.memberships.create!(event:)
    rent = create(:canonical_transaction, memo: "JANUARY RENT", category_slug: "rent")
    create(:canonical_event_mapping, event:, canonical_transaction: rent)

    get :statement_of_activity, params: { id: group.id, start: "1970-01-01" }

    frame = page.at_css("turbo-frame#statement_of_activity_rent")
    expect(frame["loading"]).to eq("lazy")
    expect(frame["src"]).to eq(statement_of_activity_admin_event_group_path(group, category: "rent", start: "1970-01-01"))
    expect(response.body).not_to include("JANUARY RENT")

    get :statement_of_activity, params: { id: group.id, start: "1970-01-01", category: "rent" }

    expect(response).to have_http_status(:ok)
    expect(page.at_css("turbo-frame#statement_of_activity_rent")).to be_present
    expect(page.at_css("#main")).to be_nil
    expect(response.body).to include("JANUARY RENT", event.name)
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
  include AdminUiParityHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  it "keeps the new shared document page as it was without the flag" do
    get :new

    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_nil
    expect(page.at_css("[data-controller~='file-upload']")).to be_nil
  end

  it "uploads shared documents with the drop zone form inside the admin shell with the flag" do
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)

    get :new

    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_present
    expect(page.at_css("[data-controller~='new-document'] input[type=file][name='document[file]']")).to be_present
    expect(form_fields("post", documents_path)).to include("document[file]", "document[name]", "document[category]", "document[event_id]")
  end

  it "serves the drop zone form into the common documents modal's frame with the flag" do
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)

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

    it "stays out of the admin shell without the flag" do
      get :show, params: { id: document.slug }
      expect(page.at_css("main.admin-app")).to be_nil

      get :edit, params: { id: document.slug }
      expect(page.at_css("main.admin-app")).to be_nil
    end

    it "shows, edits and re-renders a failed update inside the admin shell with the flag" do
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)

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
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    event = create(:event)
    get :new, params: { event_id: event.slug }

    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_nil
  end
end
