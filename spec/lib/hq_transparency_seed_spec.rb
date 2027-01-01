# frozen_string_literal: true

require "rails_helper"

RSpec.describe HQTransparencySeed do
  let(:source) { described_class::SOURCE.to_s }
  let(:headers) { { "X-HCB-Transaction-Engine" => "ledger" } }
  let(:output) { StringIO.new }
  let(:settled) do
    {
      id: "txn_settled",
      memo: "public purchase",
      date: "2025-09-12",
      amount_cents: -1200,
      pending: false,
      receipts: { missing: true },
      user: { id: "usr_public" },
      tags: [{ label: "Ops" }]
    }
  end
  let(:pending) { { id: "txn_pending", date: "2025-09-13", amount_cents: 2300, pending: true } }

  before do
    stub_request(:get, source).with(headers:).to_return(
      body: { name: "Hack Club HQ", transparent: true, created_at: "2019-05-16T12:52:11Z" }.to_json
    )
    stub_request(:get, "#{source}/transactions").with(headers:, query: { page: 1, per_page: 100, expand: "tag" })
                                                .to_return(body: [settled].to_json, headers: { "X-Next-Page" => "2" })
  end

  it "follows pagination and seeds both transaction engines without duplicating rows on rerun" do
    stub_request(:get, "#{source}/transactions").with(headers:, query: { page: 2, per_page: 100, expand: "tag" })
                                                .to_return(body: [settled, pending].to_json)

    event = described_class.new(output:).run
    expect { described_class.new(output:).run }.not_to change(Ledger::Item, :count)

    expect(event).to have_attributes(slug: "hq-clone", name: "Hack Club HQ", is_public: true)
    expect(event.organizer_positions.pluck(:role)).to contain_exactly("manager", "member", "reader")
    expect(event.ledger.items.pluck(:amount_cents, :status)).to contain_exactly([-1200, "settled"], [2300, "pending"])
    expect(event.canonical_pending_transactions.pluck(:memo, :date)).to eq([["Transaction", Date.new(2025, 9, 13)]])

    transaction = event.canonical_transactions.sole
    expect(transaction).to have_attributes(transaction_source: nil, bank_account_name: "Csv")
    item = transaction.ledger_item
    expect(item).to have_attributes(memo: "public purchase", receipt_required: true, author: be_in(event.users))
    expect(item.tags.pluck(:label)).to eq(["Ops"])
    expect(item.hcb_code).to have_attributes(event:, hcb_code: transaction.hcb_code)
    expect(item.hcb_code.tags.pluck(:label)).to eq(["Ops"])
  end

  it "stops requesting pages when the transaction limit is reached" do
    event = described_class.new(limit: 1, output:).run

    expect(event.ledger.items.count).to eq(1)
    expect(event.canonical_pending_transactions).to be_empty
  end
end
