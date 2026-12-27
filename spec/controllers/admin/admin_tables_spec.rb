# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  describe "#employee_payments" do
    it "keeps the pagination footer when the page has no payments" do
      get :employee_payments, params: { page: 2 }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No payments found!")
      expect(response.body).to include("table-footer")
    end
  end

  describe "#wires" do
    it "colours the status pill with the wire's own colour" do
      # A wire looks up its bank's country from the BIC on Column.
      stub_request(:get, /api\.column\.com\/institutions\//)
        .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
      create(:wire, :pending, event: create(:event, :with_positive_balance))

      get :wires

      expect(response.body).to include("badge admin-status ml-0 bg-muted\">Pending<")
    end
  end
end
