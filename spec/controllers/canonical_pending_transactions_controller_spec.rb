# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalPendingTransactionsController do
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
      transfer_type: "repayment", repaid_ledger_item_ids: [expense.ledger_item.id]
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
      # CTs and CPTs have separate id sequences and share a ledger item when their
      # fallback `HCB-000-<id>` codes match, so pick an id no CT can share.
      expense = create(:canonical_pending_transaction, id: [CanonicalTransaction.maximum(:id).to_i, CanonicalPendingTransaction.maximum(:id).to_i].max + 1_000, event: create(:event), amount_cents: -100_00, category_slug: "food-fun")
      disbursement = create_repayment(expense)
      create_session(create(:user, :make_admin), verified: true)

      post(:set_category, params: { id: expense.id, canonical_pending_transaction: { category_slug: "rent" } }, as: :html)

      expect(expense.reload.category.slug).to eq("rent")
      expect(transfer_categories(disbursement)).to eq(["rent"] * 4)
    end

    it "sets the transaction category" do
      user = create(:user, :make_admin)
      cpt = create(:canonical_pending_transaction)
      create_session(user, verified: true)

      post(:set_category, params: { id: cpt.id, canonical_pending_transaction: { category_slug: "rent" } }, as: :html)

      expect(flash[:success]).to eq("Transaction category was successfully updated.")
      expect(response).to redirect_to(canonical_pending_transaction_path(cpt))

      cpt.reload
      expect(cpt.category.slug).to eq("rent")
      expect(cpt.category_mapping.assignment_strategy).to eq("manual")
    end
  end

  it "clears the transaction category if the param is blank" do
    user = create(:user, :make_admin)
    cpt = create(:canonical_pending_transaction, category_slug: "rent")
    create_session(user, verified: true)

    post(:set_category, params: { id: cpt.id, canonical_pending_transaction: { category_slug: "" } }, as: :html)

    expect(flash[:success]).to eq("Transaction category was successfully updated.")
    expect(response).to redirect_to(canonical_pending_transaction_path(cpt))

    expect(cpt.reload.category).to be_nil
  end
end
