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

  let(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  def contracts_in_both_layouts
    Flipper.disable(Admin::SidebarLayout::FLAG)
    yield
    expect(response).to have_http_status(:ok)
    before = form_contracts

    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    yield
    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_present

    [before, form_contracts]
  end

  def expect_one_page_heading(text)
    headings = page.css("#main h1, #main h2").map { |h| h.text.squish }
    expect(headings).to include(text)
    expect(page.css("#main h1")).to be_empty
  end

  describe "#transaction" do
    let(:canonical_transaction) { create(:canonical_transaction, memo: "WISE INC 1234", transaction_source: create(:raw_csv_transaction)) }

    it "submits the same mapping forms in both layouts" do
      before, after = contracts_in_both_layouts { get :transaction, params: { id: canonical_transaction.id } }

      expect(after).to match_array(before)
      expect_one_page_heading("Transaction #{canonical_transaction.id}")
    end
  end

  describe "#google_workspace_process" do
    %w[creating configuring verifying verification_error verified].each do |state|
      it "submits the same forms in both layouts while #{state}" do
        g_suite = create(:g_suite, aasm_state: state, verification_key: "abc123")

        before, after = contracts_in_both_layouts { get :google_workspace_process, params: { id: g_suite.id } }

        expect(after).to match_array(before)
        expect_one_page_heading("Google Workspace ##{g_suite.id}")
      end
    end

    it "offers the same revocation actions in both layouts while a revocation is pending" do
      g_suite = create(:g_suite, aasm_state: "verified")
      GSuite::Revocation.new(g_suite:, reason: :other, other_reason: "testing", scheduled_at: 2.weeks.from_now).save!(validate: false)

      Flipper.disable(Admin::SidebarLayout::FLAG)
      get :google_workspace_process, params: { id: g_suite.id }
      before = page.css("#main a[data-turbo-method=delete]").map { |a| a["href"] }.sort

      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      get :google_workspace_process, params: { id: g_suite.id }
      after = page.css("#main a[data-turbo-method=delete]").map { |a| a["href"] }.sort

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

  let(:admin) { create(:user, :make_admin) }

  before do
    create_session(admin, verified: true)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
  end

  it "titles the statement of activity once" do
    group = Event::Group.create!(name: "Scrapyard", user: admin)
    get :statement_of_activity, params: { id: group.id }

    expect(response).to have_http_status(:ok)
    expect(page.css("#main h2").map { |h| h.text.squish }).to include("Statement of activity")
    expect(page.css("#main h1")).to be_empty
  end
end
