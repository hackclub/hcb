# frozen_string_literal: true

require "rails_helper"

# Covers the /admin/raw_transaction_new form: it posts a hand-rolled set of
# param names (no model), so a renamed field would silently stop reaching
# RawCsvTransactionService::Create.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  def form_params(**overrides)
    {
      unique_bank_identifier: "FSMAIN",
      date: "2021-03-01",
      memo: "ACH CREDIT SOMEBODY",
      amount: "500.00",
    }.merge(overrides)
  end

  it "creates the transaction, reading the amount as dollars" do
    expect { post :raw_transaction_create, params: form_params }
      .to change(RawCsvTransaction, :count).by(1)

    transaction = RawCsvTransaction.order(:created_at).last
    expect(transaction.unique_bank_identifier).to eq("FSMAIN")
    expect(transaction.date_posted).to eq(Date.new(2021, 3, 1))
    expect(transaction.memo).to eq("ACH CREDIT SOMEBODY")
    expect(transaction.amount_cents).to eq(50_000)
    expect(flash[:success]).to eq("Success")
  end

  it "accepts a negative amount for money leaving the account" do
    post :raw_transaction_create, params: form_params(amount: "-42.50")
    expect(RawCsvTransaction.order(:created_at).last.amount_cents).to eq(-4_250)
  end

  it "sends the admin back to the form with what they typed when it fails" do
    allow(RawCsvTransactionService::Create).to receive(:new).and_raise(ArgumentError, "bad date")

    post :raw_transaction_create, params: form_params

    expect(response).to redirect_to(raw_transaction_new_admin_index_path(form_params))
    expect(flash[:error]).to eq("bad date")
  end

  it "sends the admin back to the empty form without the sidebar flag" do
    Flipper.disable(Admin::SidebarLayout::FLAG)
    allow(RawCsvTransactionService::Create).to receive(:new).and_raise(ArgumentError, "bad date")

    post :raw_transaction_create, params: form_params

    expect(response).to redirect_to(raw_transaction_new_admin_index_path)
    expect(flash[:error]).to eq("bad date")
  end

  context "when rendering the form" do
    render_views

    it "offers the bank identifiers we have transactions for, defaulting to FSMAIN" do
      allow_any_instance_of(described_class)
        .to receive(:known_bank_identifiers).and_return(%w[FSMAIN SVB])

      get :raw_transaction_new

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(<option selected="selected" value="FSMAIN">FSMAIN</option>))
      expect(response.body).to include(%(<option value="SVB">SVB</option>))
    end

    it "posts the four params the controller reads" do
      get :raw_transaction_new

      expect(form_fields("post", raw_transaction_create_admin_index_path))
        .to eq(%w[amount date memo unique_bank_identifier])
      # Was a free-text field with a YYYY-MM-DD placeholder; a date input
      # submits the same format, which the service already parses.
      expect(page.at_css("input[name=date]")["type"]).to eq("date")
    end
  end
end
