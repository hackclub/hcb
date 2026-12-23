# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalTransactionsController do
  include SessionSupport
  render_views

  # An expense on one organization, repaid by a transfer from another.
  def create_repayment(expense)
    requestor = create(:user)
    source_event = create(:event, :with_positive_balance)
    create(:organizer_position, event: source_event, user: requestor)
    DisbursementService::Create.new(
      name: "Repayment", amount: "100.00", requested_by_id: requestor.id,
      source_event_id: source_event.id, destination_event_id: expense.event.id,
      transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id
    ).run
  end

  def transfer_categories(disbursement)
    disbursement.reload
    [
      disbursement.raw_pending_outgoing_disbursement_transaction.canonical_pending_transaction.category&.slug,
      disbursement.raw_pending_incoming_disbursement_transaction.canonical_pending_transaction.category&.slug,
      disbursement.source_transaction_category&.slug,
      disbursement.destination_transaction_category&.slug
    ]
  end

  describe "#set_category" do
    it "sets the category across a repayment's chain" do
      expense = create(:canonical_transaction, event: create(:event), amount_cents: -100_00, category_slug: "food-fun")
      disbursement = create_repayment(expense)
      create_session(create(:user, :make_admin), verified: true)

      post(:set_category, params: { id: expense.id, canonical_transaction: { category_slug: "rent" } }, as: :html)

      expect(expense.reload.category.slug).to eq("rent")
      expect(transfer_categories(disbursement)).to eq(["rent"] * 4)
    end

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

    let_it_be(:admin) { create(:user, :make_admin) }
    let_it_be(:ct) { create(:canonical_transaction) }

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
