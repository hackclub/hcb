# frozen_string_literal: true

require "rails_helper"

RSpec.describe Column::SweepJob do
  let(:fs_main_id) { "bacc_fsmain" }
  let(:wednesday) { Time.utc(2026, 12, 2, 17, 0, 0) }

  before do
    stub_const("ColumnService::Accounts::FS_MAIN", fs_main_id)
    create(:event, id: EventMappingEngine::EventIds::SVB_SWEEPS)

    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:COLUMN_SWEEP, :COUNTERPARTY_ACCOUNT_NUMBER).and_return("123456789")
    allow(Credentials).to receive(:fetch).with(:COLUMN_SWEEP, :COUNTERPARTY_ROUTING_NUMBER).and_return("021000021")
    allow(Credentials).to receive(:fetch).with(:COLUMN, ColumnService::ENVIRONMENT, :DEFAULT_ACCOUNT_NUMBER).and_return("acno_default")

    allow(Rails.error).to receive(:unexpected)
    stub_transfer_list
  end

  def stub_balance(cents)
    stub_request(:get, "https://api.column.com/bank-accounts/#{fs_main_id}")
      .to_return(status: 200, body: { balances: { available_amount: cents } }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def stub_transfer(status: "INITIATED")
    stub_request(:post, "https://api.column.com/transfers/ach")
      .to_return(status: 200, body: { id: "acht_123", status: }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def stub_transfer_list(*pages)
    pages = [{ transfers: [], has_more: false }] if pages.empty?
    stub_request(:get, /\Ahttps:\/\/api\.column\.com\/transfers\/ach/)
      .to_return(*pages.map { |page| { status: 200, body: page.to_json, headers: { "Content-Type" => "application/json" } } })
  end

  def run
    travel_to(wednesday) { described_class.perform_now }
  end

  it "pushes the excess out of Column when above the floating balance" do
    stub_balance(described_class::FLOATING_BALANCE + 1_000_000_00)
    transfer = stub_transfer

    run

    expect(transfer.with { |req|
      body = Rack::Utils.parse_nested_query(req.body)
      req.headers["Idempotency-Key"] == "column_sweep_2026-12-02" &&
        body["type"] == "CREDIT" &&
        body["amount"] == "100000000" &&
        body["account_number_id"] == "acno_default" &&
        body["counterparty"] == { "account_number" => "123456789", "routing_number" => "021000021" } &&
        body["company_entry_description"] == "HCB-SWEEP" &&
        body["same_day"] == "true"
    }).to have_been_requested.once
  end

  it "pulls the shortfall into Column when below the floating balance and under the review threshold" do
    stub_balance(described_class::FLOATING_BALANCE - 100_000_00)
    transfer = stub_transfer

    run

    expect(transfer.with { |req|
      body = Rack::Utils.parse_nested_query(req.body)
      body["type"] == "DEBIT" && body["amount"] == "10000000"
    }).to have_been_requested.once
  end

  it "does nothing when the balance is exactly the floating balance" do
    stub_balance(described_class::FLOATING_BALANCE)
    transfer = stub_transfer

    run

    expect(transfer).not_to have_been_requested
  end

  it "holds pulls over the review threshold until approved" do
    stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD - 1)
    transfer = stub_transfer

    run

    expect(transfer).not_to have_been_requested
    expect(Rails.error).to have_received(:unexpected).with(/Requires human approval/)
  end

  it "sends an approved large pull and consumes the approval" do
    Flipper.enable(described_class::BYPASS_FLAG)
    stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD - 1)
    transfer = stub_transfer

    run

    expect(transfer).to have_been_requested.once
    expect(Flipper.enabled?(described_class::BYPASS_FLAG)).to be(false)
  end

  it "consumes the approval before sending, so a failed attempt needs a fresh approval" do
    Flipper.enable(described_class::BYPASS_FLAG)
    stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD - 1)
    stub_request(:post, "https://api.column.com/transfers/ach").to_return(status: 500)

    expect { run }.to raise_error(Faraday::ServerError)
    expect(Flipper.enabled?(described_class::BYPASS_FLAG)).to be(false)
  end

  it "sends a pull of exactly the review threshold without approval" do
    stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD)
    transfer = stub_transfer

    run

    expect(transfer).to have_been_requested.once
  end

  it "doesn't consume the approval on a pull that didn't need it" do
    Flipper.enable(described_class::BYPASS_FLAG)
    stub_balance(described_class::FLOATING_BALANCE - 100_000_00)
    stub_transfer

    run

    expect(Flipper.enabled?(described_class::BYPASS_FLAG)).to be(true)
  end

  it "skips while a previous sweep is still in flight" do
    stub_balance(described_class::FLOATING_BALANCE - 100_000_00)
    stub_transfer_list({ transfers: [{ id: "acht_old", status: "SUBMITTED", company_entry_description: "HCB-SWEEP" }], has_more: false })
    transfer = stub_transfer

    run

    expect(transfer).not_to have_been_requested
    expect(Rails.error).to have_received(:unexpected).with(/acht_old is still SUBMITTED/)
  end

  it "finds an in-flight sweep on a later page" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    list = stub_transfer_list(
      { transfers: [{ id: "acht_payout", status: "SUBMITTED", company_entry_description: "PAYOUT" }], has_more: true },
      { transfers: [{ id: "acht_old", status: "INITIATED", company_entry_description: "HCB-SWEEP" }], has_more: false }
    )
    transfer = stub_transfer

    run

    expect(list).to have_been_requested.twice
    expect(a_request(:get, /\/transfers\/ach\?.*starting_after=acht_payout/)).to have_been_made
    expect(transfer).not_to have_been_requested
  end

  it "sweeps when previous sweeps have settled" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    stub_transfer_list({ transfers: [{ id: "acht_old", status: "SETTLED", company_entry_description: "HCB-SWEEP" }], has_more: false })
    transfer = stub_transfer

    run

    expect(transfer).to have_been_requested.once
  end

  it "refuses to transfer when the transfer list response is unexpected" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    stub_transfer_list({ data: [] })
    transfer = stub_transfer

    expect { run }.to raise_error(described_class::UnexpectedResponseError)
    expect(transfer).not_to have_been_requested
  end

  it "alerts when Column holds the transfer for review" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    stub_transfer(status: "MANUAL_REVIEW")

    run

    expect(Rails.error).to have_received(:unexpected).with(/acht_123 .* is MANUAL_REVIEW/)
  end

  it "alerts when the balance is under the minimum average balance" do
    Flipper.enable(described_class::BYPASS_FLAG)
    stub_balance(described_class::MINIMUM_AVG_BALANCE - 1)
    transfer = stub_transfer

    run

    expect(Rails.error).to have_received(:unexpected).with(/is under/)
    expect(transfer).to have_been_requested.once
  end

  it "refuses to transfer when the counterparty isn't configured" do
    allow(Credentials).to receive(:fetch).with(:COLUMN_SWEEP, :COUNTERPARTY_ACCOUNT_NUMBER).and_return(nil)
    stub_balance(described_class::FLOATING_BALANCE + 1_000_00)
    transfer = stub_transfer

    expect { run }.to raise_error(described_class::MissingCounterpartyError)
    expect(transfer).not_to have_been_requested
  end

  it "skips Fed holidays" do
    balance = stub_balance(described_class::FLOATING_BALANCE + 1_000_00)
    transfer = stub_transfer

    travel_to(Time.utc(2026, 12, 25, 17, 0, 0)) { described_class.perform_now }

    expect(balance).not_to have_been_requested
    expect(transfer).not_to have_been_requested
  end

  it "skips weekends" do
    balance = stub_balance(described_class::FLOATING_BALANCE + 1_000_00)

    travel_to(Time.utc(2026, 12, 5, 17, 0, 0)) { described_class.perform_now }

    expect(balance).not_to have_been_requested
  end
end
