# frozen_string_literal: true

require "rails_helper"

RSpec.describe Export::Event::Transactions::Ledger do
  let(:event) { create(:event) }
  let(:date) { Date.new(2026, 1, 1) }

  let(:injected_text) do
    <<~LEDGER.chomp
      Jane
          Income:Donation   USD 1.00

      2026/01/02 * Forged payee
          Expenses:Forged   USD 5000.00
      \r\tinclude /example.ledger
    LEDGER
  end
  let(:injected_text_on_one_line) do
    "Jane Income:Donation USD 1.00 2026/01/02 * Forged payee Expenses:Forged USD 5000.00 include /example.ledger"
  end

  def export_content
    described_class.new(requested_by: create(:user), event_id: event.id, public_only: false).content
  end

  def create_transaction(**attributes)
    create(:canonical_transaction, date:, **attributes).tap do |canonical_transaction|
      create(:canonical_event_mapping, canonical_transaction:, event:)
    end
  end

  it "leaves an ordinary memo unchanged" do
    create_transaction(amount_cents: 1_00, custom_memo: "Pizza & drinks: José's 1/2 share")

    expect(export_content).to eq(<<~LEDGER)
      2026/01/01 * Pizza & drinks: José's 1/2 share
          Income:Transfer                         USD 1.00
    LEDGER
  end

  it "drops whitespace around a memo" do
    # Saving strips custom memos, but HcbCode#update_custom_memo! skips callbacks
    create_transaction(amount_cents: 1_00).update_columns(custom_memo: "\n  Pizza \t")

    expect(export_content).to eq(<<~LEDGER)
      2026/01/01 * Pizza
          Income:Transfer                         USD 1.00
    LEDGER
  end

  it "keeps a multi-line memo on the payee line of an incoming transaction" do
    create_transaction(amount_cents: 1_00, custom_memo: injected_text)

    expect(export_content).to eq(<<~LEDGER)
      2026/01/01 * #{injected_text_on_one_line}
          Income:Transfer                         USD 1.00
    LEDGER
  end

  it "keeps a multi-line memo on the payee line of an outgoing transaction" do
    create_transaction(amount_cents: -1_00, custom_memo: injected_text)

    expect(export_content).to eq(<<~LEDGER)
      2026/01/01 * #{injected_text_on_one_line}
          Expenses:Transfer                      USD -1.00
    LEDGER
  end

  it "keeps multi-line merchant data and comments on their own metadata lines" do
    raw_stripe_transaction = create(:raw_stripe_transaction, amount_cents: -1_00)
    raw_stripe_transaction.stripe_transaction["merchant_data"]["name"] = injected_text
    raw_stripe_transaction.save!
    canonical_transaction = create_transaction(
      amount_cents: -1_00,
      custom_memo: "Bakery",
      transaction_source: raw_stripe_transaction
    )
    create(:comment, commentable: canonical_transaction.ledger_item, content: injected_text, admin_only: false)

    lines = export_content.lines

    expect(lines.size).to eq(4)
    expect(lines[0]).to eq("2026/01/01 * Bakery\n")
    expect(lines[1]).to start_with("    ; merchant: ").and include("Forged payee")
    expect(lines[2]).to start_with("    ; comments: ").and include("Forged payee")
    expect(lines[3]).to start_with("    Expenses:Bakeries ")
  end
end
