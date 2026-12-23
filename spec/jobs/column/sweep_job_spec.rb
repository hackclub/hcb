# frozen_string_literal: true

require "rails_helper"

RSpec.describe Column::SweepJob do
  let(:fs_main_id) { "bacc_fsmain" }
  let(:wednesday) { Time.utc(2026, 12, 2, 17, 0, 0) }
  let(:thursday) { Time.utc(2026, 12, 3, 17, 0, 0) }
  let(:friday) { Time.utc(2026, 12, 4, 17, 0, 0) }

  before do
    stub_const("ColumnService::Accounts::FS_MAIN", fs_main_id)
    sweeps_event = create(:event, id: EventMappingEngine::EventIds::SVB_SWEEPS)
    stub_request(:post, "https://api.column.com/bank-accounts/#{fs_main_id}/account-numbers")
      .to_return(status: 200, body: { id: "acno_sweeps", account_number: "123456789012", routing_number: "121145349", bic: "CLNOUS66" }.to_json, headers: { "Content-Type" => "application/json" })
    Column::AccountNumber.create!(event: sweeps_event)

    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:COLUMN_SWEEP, :COUNTERPARTY_ACCOUNT_NUMBER).and_return("123456789")
    allow(Credentials).to receive(:fetch).with(:COLUMN_SWEEP, :COUNTERPARTY_ROUTING_NUMBER).and_return("021000021")

    allow(Rails.error).to receive(:unexpected)
    allow(Appsignal::CheckIn).to receive(:cron)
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

  # Settled the week before, unless told otherwise.
  def sweep(**attributes)
    { id: "acht_old", status: "SETTLED", type: "CREDIT", is_incoming: false, company_entry_description: "HCB-SWEEP", created_at: "2026-11-27T17:00:05Z", **attributes }
  end

  def stub_sweeps(*sweeps)
    stub_transfer_list({ transfers: sweeps, has_more: false })
  end

  def run(at: thursday)
    travel_to(at) { described_class.perform_now }
  end

  it "pushes the excess out of Column when above the floating balance" do
    stub_balance(described_class::FLOATING_BALANCE + 1_000_000_00)
    transfer = stub_transfer

    run

    expect(transfer.with { |req|
      body = Rack::Utils.parse_nested_query(req.body)
      req.headers["Idempotency-Key"] == "column_sweep_2026-12-03" &&
        body["type"] == "CREDIT" &&
        body["amount"] == "100000000" &&
        body["account_number_id"] == "acno_sweeps" &&
        body["counterparty"] == { "account_number" => "123456789", "routing_number" => "021000021" } &&
        body["company_entry_description"] == "HCB-SWEEP" &&
        body["same_day"] == "true"
    }).to have_been_requested.once
  end

  it "pulls the shortfall into Column when below the pull trigger and under the review threshold" do
    stub_balance(described_class::FLOATING_BALANCE - 300_000_00)
    transfer = stub_transfer

    run

    expect(transfer.with { |req|
      body = Rack::Utils.parse_nested_query(req.body)
      body["type"] == "DEBIT" && body["amount"] == "30000000"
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
    stub_balance(described_class::FLOATING_BALANCE - 300_000_00)
    transfer = stub_transfer

    run

    expect(transfer).to have_been_requested.once
    expect(Flipper.enabled?(described_class::BYPASS_FLAG)).to be(true)
  end

  it "skips and alerts while a previous sweep is holding up the weekly sweep" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    stub_sweeps(sweep(status: "SUBMITTED", created_at: "2026-12-02T17:00:05Z"))
    transfer = stub_transfer

    run

    expect(transfer).not_to have_been_requested
    expect(Rails.error).to have_received(:unexpected).with(/acht_old is still SUBMITTED/)
  end

  it "skips quietly while a recent sweep settles" do
    stub_balance(described_class::FLOATING_BALANCE + 2_000_000_00)
    stub_sweeps(sweep(status: "SUBMITTED", created_at: "2026-12-03T17:00:05Z"))
    transfer = stub_transfer

    run(at: friday)

    expect(transfer).not_to have_been_requested
    expect(Rails.error).not_to have_received(:unexpected)
  end

  it "alerts on any day while Column holds a sweep for review" do
    stub_balance(described_class::FLOATING_BALANCE)
    stub_sweeps(sweep(status: "MANUAL_REVIEW"))

    run(at: wednesday)

    expect(Rails.error).to have_received(:unexpected).with(/acht_old is still MANUAL_REVIEW/)
  end

  it "alerts when the balance is under the minimum average balance while a sweep is in flight" do
    Flipper.enable(described_class::BYPASS_FLAG)
    stub_balance(described_class::MINIMUM_AVG_BALANCE - 1)
    stub_sweeps(sweep(status: "SUBMITTED", created_at: "2026-12-01T17:00:05Z"))
    transfer = stub_transfer

    run(at: wednesday)

    expect(Rails.error).to have_received(:unexpected).with(/is under/)
    expect(transfer).not_to have_been_requested
  end

  it "looks back far enough to find a sweep that's been stuck since last week" do
    stub_balance(described_class::FLOATING_BALANCE)

    run

    expect(a_request(:get, "https://api.column.com/transfers/ach").with(query: hash_including("created.gte" => "2026-11-19T17:00:00Z"))).to have_been_made
  end

  it "finds an in-flight sweep on a later page" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    list = stub_transfer_list(
      { transfers: [{ id: "acht_payout", status: "SUBMITTED", company_entry_description: "PAYOUT" }], has_more: true },
      { transfers: [sweep(status: "INITIATED")], has_more: false }
    )
    transfer = stub_transfer

    run

    expect(list).to have_been_requested.twice
    expect(a_request(:get, /\/transfers\/ach\?.*starting_after=acht_payout/)).to have_been_made
    expect(transfer).not_to have_been_requested
  end

  it "sweeps when previous sweeps have settled" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    stub_sweeps(sweep)
    transfer = stub_transfer

    run

    expect(transfer).to have_been_requested.once
  end

  describe "on a day without a weekly sweep" do
    it "leaves a surplus of exactly the large surplus alone" do
      stub_balance(described_class::FLOATING_BALANCE + described_class::LARGE_SURPLUS)
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).not_to have_been_requested
      expect(Rails.error).not_to have_received(:unexpected)
    end

    it "pushes a larger surplus" do
      stub_balance(described_class::FLOATING_BALANCE + described_class::LARGE_SURPLUS + 1)
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).to have_been_requested.once
    end

    it "leaves a shortfall of exactly the review threshold alone" do
      stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD)
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).not_to have_been_requested
      expect(Rails.error).not_to have_received(:unexpected)
    end

    it "asks for approval for a larger shortfall" do
      stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD - 1)
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).not_to have_been_requested
      expect(Rails.error).to have_received(:unexpected).with(/Requires human approval/)
    end

    it "pulls a larger shortfall once approved" do
      Flipper.enable(described_class::BYPASS_FLAG)
      stub_balance(described_class::FLOATING_BALANCE - described_class::MANUAL_REVIEW_THRESHOLD - 1)
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).to have_been_requested.once
    end

    %w[RETURNED CANCELED].each do |status|
      it "doesn't repeat a large push after one was #{status}" do
        stub_balance(described_class::FLOATING_BALANCE + 2_000_000_00)
        stub_sweeps(sweep(status:, created_at: "2026-12-01T17:00:05Z"))
        transfer = stub_transfer

        run(at: wednesday)

        expect(transfer).not_to have_been_requested
      end
    end

    it "pushes a large surplus again once a later push has settled" do
      stub_balance(described_class::FLOATING_BALANCE + 2_000_000_00)
      stub_sweeps(sweep(id: "acht_new"), sweep(status: "RETURNED", created_at: "2026-11-24T17:00:05Z"))
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).to have_been_requested.once
    end

    it "still pushes a large surplus after a returned pull" do
      stub_balance(described_class::FLOATING_BALANCE + 2_000_000_00)
      stub_sweeps(sweep(status: "RETURNED", type: "DEBIT"))
      transfer = stub_transfer

      run(at: wednesday)

      expect(transfer).to have_been_requested.once
    end
  end

  describe "the weekly sweep" do
    it "doesn't pull at exactly the pull trigger" do
      stub_balance(described_class::PULL_TRIGGER)
      transfer = stub_transfer

      run

      expect(transfer).not_to have_been_requested
    end

    it "pulls just below the pull trigger" do
      stub_balance(described_class::PULL_TRIGGER - 1)
      transfer = stub_transfer

      run

      expect(transfer).to have_been_requested.once
    end

    it "pushes a large surplus after a push failed earlier in the week" do
      stub_balance(described_class::FLOATING_BALANCE + 2_000_000_00)
      stub_sweeps(sweep(status: "RETURNED", created_at: "2026-12-01T17:00:05Z"))
      transfer = stub_transfer

      run

      expect(transfer).to have_been_requested.once
    end

    it "runs on Friday when there wasn't one on Thursday" do
      stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
      stub_sweeps(sweep(created_at: "2026-12-02T23:59:59Z"))
      transfer = stub_transfer

      run(at: friday)

      expect(transfer).to have_been_requested.once
    end

    it "runs on the Friday after a Thursday holiday" do
      stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
      transfer = stub_transfer

      run(at: Time.utc(2026, 11, 26, 17, 0, 0)) # Thanksgiving
      expect(transfer).not_to have_been_requested

      run(at: Time.utc(2026, 11, 27, 17, 0, 0))
      expect(transfer).to have_been_requested.once
    end

    %w[SETTLED RETURNED CANCELED].each do |status|
      it "doesn't run again on Friday after a Thursday sweep that's #{status}" do
        stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
        stub_sweeps(sweep(status:, created_at: "2026-12-03T00:00:00Z"))
        transfer = stub_transfer

        run(at: friday)

        expect(transfer).not_to have_been_requested
      end
    end
  end

  describe "when paused" do
    before { Flipper.enable(described_class::PAUSE_FLAG) }

    it "reports the transfer it would have sent without sending it" do
      stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
      transfer = stub_transfer

      run

      expect(transfer).not_to have_been_requested
      expect(Rails.error).to have_received(:unexpected).with(/is paused .* would have sent a \$100,000\.00 CREDIT/)
    end

    it "keeps the approval for a large pull" do
      Flipper.enable(described_class::BYPASS_FLAG)
      stub_balance(described_class::FLOATING_BALANCE - 450_000_00)
      transfer = stub_transfer

      run

      expect(transfer).not_to have_been_requested
      expect(Flipper.enabled?(described_class::BYPASS_FLAG)).to be(true)
    end

    it "still asks for approval for a large pull" do
      stub_balance(described_class::FLOATING_BALANCE - 450_000_00)

      run

      expect(Rails.error).to have_received(:unexpected).with(/Requires human approval/)
    end
  end

  describe "cron check-in" do
    it "checks in after a run" do
      stub_balance(described_class::FLOATING_BALANCE)

      run

      expect(Appsignal::CheckIn).to have_received(:cron).with("column_sweep_job").once
    end

    it "checks in on a holiday" do
      run(at: Time.utc(2026, 12, 25, 17, 0, 0))

      expect(Appsignal::CheckIn).to have_received(:cron).with("column_sweep_job").once
    end

    it "doesn't check in when the run fails" do
      stub_transfer_list({ data: [] })

      expect { run }.to raise_error(described_class::UnexpectedResponseError)
      expect(Appsignal::CheckIn).not_to have_received(:cron)
    end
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

  it "lists sweeps before reading the balance" do
    stub_balance(described_class::FLOATING_BALANCE)
    expect(ColumnService).to receive(:get).with("/transfers/ach", anything).ordered.and_call_original
    expect(ColumnService).to receive(:get).with("/bank-accounts/#{fs_main_id}").ordered.and_call_original

    run
  end

  it "recognizes a sweep by its idempotency key alone" do
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    stub_sweeps(sweep(status: "INITIATED", company_entry_description: nil, idempotency_key: "column_sweep_2026-12-02"))
    transfer = stub_transfer

    run

    expect(transfer).not_to have_been_requested
  end

  [
    ["an incoming transfer", { is_incoming: true }],
    ["another transfer with a similar description", { company_entry_description: nil, description: "HCB-SWEEP: rent" }],
  ].each do |label, attributes|
    it "doesn't mistake #{label} for a sweep" do
      stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
      stub_sweeps(sweep(status: "SUBMITTED", created_at: "2026-12-03T12:00:00Z", **attributes))
      transfer = stub_transfer

      run

      expect(transfer).to have_been_requested.once
    end
  end

  it "refuses to transfer when the scan hits its page limit" do
    stub_const("#{described_class}::MAX_PAGES", 2)
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    page = { transfers: [{ id: "acht_payout", status: "SETTLED", company_entry_description: "PAYOUT" }], has_more: true }
    stub_transfer_list(page, page)
    transfer = stub_transfer

    expect { run }.to raise_error(described_class::UnexpectedResponseError, /Too many/)
    expect(transfer).not_to have_been_requested
  end

  [
    ["is missing has_more", { transfers: [] }],
    ["has an empty page with more to come", { transfers: [], has_more: true }],
    ["has a sweep without a status", { transfers: [{ id: "acht_old", company_entry_description: "HCB-SWEEP", created_at: "2026-11-26T17:00:05Z" }], has_more: false }],
    ["has a sweep without a created_at", { transfers: [{ id: "acht_old", company_entry_description: "HCB-SWEEP", status: "SETTLED" }], has_more: false }],
  ].each do |label, page|
    it "refuses to transfer when the transfer list #{label}" do
      stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
      stub_transfer_list(page)
      transfer = stub_transfer

      expect { run }.to raise_error(described_class::UnexpectedResponseError)
      expect(transfer).not_to have_been_requested
    end
  end

  it "refuses to transfer when the sweeps organization has no Column account number" do
    Column::AccountNumber.delete_all
    stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    transfer = stub_transfer

    expect { run }.to raise_error(described_class::MissingAccountNumberError)
    expect(transfer).not_to have_been_requested
  end

  it "skips when another sweep holds the lock" do
    balance = stub_balance(described_class::FLOATING_BALANCE + 100_000_00)
    conn = ActiveRecord::Base.connection
    allow(conn).to receive(:select_value).and_call_original
    allow(conn).to receive(:select_value).with(/pg_try_advisory_lock/).and_return(false)

    run

    expect(balance).not_to have_been_requested
    expect(Rails.error).to have_received(:unexpected).with(/another sweep is already running/)
  end

  it "releases the lock after a run" do
    stub_balance(described_class::FLOATING_BALANCE)

    run

    # Session advisory locks are re-entrant, so taking the lock again would pass
    # even if the job never released it. Unlocking returns false only when
    # nothing is held.
    held = ActiveRecord::Base.uncached do
      ActiveRecord::Base.connection.select_value("SELECT pg_advisory_unlock(#{described_class::LOCK_KEY})")
    end
    expect(held).to be(false)
  end
end
