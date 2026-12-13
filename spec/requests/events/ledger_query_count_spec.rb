# frozen_string_literal: true

require "rails_helper"

# Records how many SQL queries it takes to render an organization's transaction
# list, so a change that makes the page slower (an N+1 on a new column, an extra
# permission lookup per row) shows up here instead of in production.
#
# The page is EventsController#ledger, which the sidebar's "Transactions" link
# opens. It shows 100 items per page by default, so the 100 items below are one
# full page.

# Measured on 2026-12-13: 247 queries for a full page of 100 items, viewed by a
# manager.
#
# This number should only ever go down. When a change removes queries, lower it
# to the new count: set it to 0, run this spec, and copy the actual count from
# the failure message (which also lists every query). If a change makes this
# spec fail because the count went up, fix the extra queries rather than raising
# the number.
LEDGER_QUERY_COUNT_BASELINE = 247

RSpec.describe "Event ledger query count", type: :request do
  include DonationSupport

  let(:user) { create(:user) }
  let(:event) { create(:event) }
  let(:other_event) { create(:event) }
  let(:stripe_card) { create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:), event:) }
  let(:sponsor) { create(:sponsor, event:) }

  before do
    create(:organizer_position, user:, event:, role: :manager)

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))

    # Creating donations, invoices and wires calls out to Stripe and Column.
    stub_donation_payment_intent_creation
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
  end

  # Each helper below creates one ledger item on the organization's ledger the
  # way production does: the linked object, its raw pending transaction, and
  # the canonical pending transaction that maps the item onto the ledger.

  def bank_account_transaction(amount_cents)
    canonical_transaction = create(:canonical_transaction, amount_cents:, memo: "Bank account transaction")
    create(:canonical_event_mapping, canonical_transaction:, event:)
  end

  def card_charge(amount_cents)
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card:, amount_cents:)
    create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents:, event:)
  end

  # Creating the transfer creates its pending transaction.
  def ach_transfer(amount_cents)
    create(:ach_transfer, event:, creator: user, amount: amount_cents)
  end

  # Creating the wire creates its pending transaction.
  def wire(amount_cents)
    create(:wire, :pending, event:, user:, amount_cents:)
  end

  def donation(amount_cents)
    donation = create(:donation, event:, aasm_state: "deposited", amount: amount_cents)
    raw_pending_donation_transaction = create(:raw_pending_donation_transaction, donation_transaction_id: donation.id.to_s, amount_cents:, date_posted: Date.current)
    create(:canonical_pending_transaction, raw_pending_donation_transaction:, amount_cents:, event:, fronted: true)
  end

  def invoice(amount_cents)
    invoice = create(:invoice, sponsor:, event:, creator: user, item_amount: amount_cents)
    raw_pending_invoice_transaction = create(:raw_pending_invoice_transaction, invoice_transaction_id: invoice.id.to_s, amount_cents:, date_posted: Date.current)
    create(:canonical_pending_transaction, raw_pending_invoice_transaction:, amount_cents:, event:, fronted: true)
  end

  def outgoing_hcb_transfer(amount_cents)
    disbursement = create(:disbursement, source_event: event, event: other_event, requested_by: user, amount: amount_cents)
    raw_pending_outgoing_disbursement_transaction = create(:raw_pending_outgoing_disbursement_transaction, disbursement:, amount_cents: -amount_cents)
    create(:canonical_pending_transaction, raw_pending_outgoing_disbursement_transaction:, amount_cents: -amount_cents, event:)
  end

  def incoming_hcb_transfer(amount_cents)
    disbursement = create(:disbursement, source_event: other_event, event:, requested_by: user, amount: amount_cents)
    raw_pending_incoming_disbursement_transaction = create(:raw_pending_incoming_disbursement_transaction, disbursement:, amount_cents:)
    create(:canonical_pending_transaction, raw_pending_incoming_disbursement_transaction:, amount_cents:, event:, fronted: true)
  end

  def fiscal_sponsorship_fee(amount_cents)
    bank_fee = create(:bank_fee, event:, amount_cents:)
    raw_pending_bank_fee_transaction = create(:raw_pending_bank_fee_transaction, bank_fee_transaction_id: bank_fee.id.to_s, amount_cents:, date_posted: Date.current)
    create(:canonical_pending_transaction, raw_pending_bank_fee_transaction:, amount_cents:, event:)
  end

  # Every SQL query the block runs, except schema lookups and query cache hits.
  def queries_during(&block)
    queries = []
    callback = lambda do |*, payload|
      next if payload[:name].in?(%w[SCHEMA CACHE]) || payload[:cached]

      queries << "#{payload[:name]}: #{payload[:sql].squish}"
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    queries
  end

  it "renders a full page of 100 transactions within the query baseline" do
    # The opening deposit pays for the transfers below. Amounts are fixed so
    # the data, and with it the count, is the same on every seed.
    bank_account_transaction(1_000_000_00)
    14.times { |i| bank_account_transaction(-(i + 1) * 1_00) }
    20.times { |i| card_charge(-(i + 1) * 2_00) }
    15.times { |i| ach_transfer((i + 1) * 3_00) }
    5.times { |i| wire((i + 1) * 40_00) }
    10.times { |i| donation((i + 1) * 5_00) }
    10.times { |i| invoice((i + 1) * 6_00) }
    10.times { |i| outgoing_hcb_transfer((i + 1) * 7_00) }
    10.times { |i| incoming_hcb_transfer((i + 1) * 8_00) }
    5.times { |i| fiscal_sponsorship_fee(-(i + 1) * 9_00) }

    # A first visit does one-off work a returning visit doesn't: it creates the
    # organization's settings row and stamps the session as seen, and both
    # writes clear the query cache. Warm up so the count is the steady-state one.
    get event_ledger_path(event)
    expect(response).to have_http_status(:ok)

    queries = queries_during { get event_ledger_path(event) }

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML5(response.body).css("tr.transaction").size).to eq(100)
    expect(queries.size).to be <= LEDGER_QUERY_COUNT_BASELINE, lambda {
      "Rendering the ledger took #{queries.size} queries, more than the baseline of #{LEDGER_QUERY_COUNT_BASELINE}:\n" +
        queries.each_with_index.map { |query, i| "#{i + 1}. #{query}" }.join("\n")
    }
  end
end
