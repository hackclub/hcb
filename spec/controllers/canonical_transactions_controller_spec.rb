# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalTransactionsController do
  include SessionSupport
  render_views

  describe "#set_category" do
    it "sets the transaction category" do
      user = create(:user, :make_admin)
      ct = create(:canonical_transaction)
      create_session(user, verified: true)

      post(:set_category, params: { id: ct.id, canonical_transaction: { category_slug: "rent" } }, as: :html)

      expect(flash[:success]).to eq("Transaction category was successfully updated.")
      expect(response).to redirect_to(canonical_transaction_path(ct))

      ct.reload
      expect(ct.category.slug).to eq("rent")
      expect(ct.category_mapping.assignment_strategy).to eq("manual")
    end
  end

  it "clears the transaction category if the param is blank" do
    user = create(:user, :make_admin)
    ct = create(:canonical_transaction, category_slug: "rent")
    create_session(user, verified: true)

    post(:set_category, params: { id: ct.id, canonical_transaction: { category_slug: "" } }, as: :html)

    expect(flash[:success]).to eq("Transaction category was successfully updated.")
    expect(response).to redirect_to(canonical_transaction_path(ct))

    expect(ct.reload.category).to be_nil
  end

  describe "the admin flash turbo stream" do
    render_views

    let(:admin) { create(:user, :make_admin) }
    let(:ct) { create(:canonical_transaction) }

    before { create_session(admin, verified: true) }

    def set_category_from_admin
      post(:set_category, params: { id: ct.id, context: "admin", canonical_transaction: { category_slug: "rent" } }, format: :turbo_stream)
    end

    it "renders the old admin flash without the sidebar flag" do
      set_category_from_admin

      expect(response.body).to include("flash--content")
      expect(response.body).not_to include("flash--toast")
    end

    it "renders the redesign's flash with the sidebar flag" do
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)

      set_category_from_admin

      expect(response.body).to include("flash--toast")
      expect(response.body).not_to include("flash--content")
    end
  end
end
