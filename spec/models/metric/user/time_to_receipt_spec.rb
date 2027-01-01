# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::TimeToReceipt do
  let_it_be(:user) { create(:user) }
  let(:created_at) { Time.zone.local(Metric.year, 6, 1, 12) }

  def attach_receipt_to(receiptable, user:, created_at:)
    receipt = Receipt.new(receiptable:, user:, upload_method: :api, created_at:)
    receipt.file.attach(
      io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/receipt.png"))),
      filename: "receipt.png", content_type: "image/png"
    )
    receipt.save!
    receipt
  end

  def hcb_code
    create(:canonical_pending_transaction).local_hcb_code.reload
  end

  # A ledger item works out its author and times from its transactions
  # whenever it changes (attaching a receipt included), so set them once the
  # receipts are on.
  def belongs_to!(code, author, pending_at: created_at, settled_at: nil)
    code.ledger_item.update_columns(author_id: author.id, pending_at:, settled_at:)
  end

  # Receipts are attached to the ledger item (#14106); the time is measured
  # from when the transaction first showed up.
  it "averages the time from the transaction showing up to each receipt on its ledger item" do
    code = hcb_code
    attach_receipt_to(code.ledger_item, user:, created_at: created_at + 1.hour)
    attach_receipt_to(code.ledger_item, user:, created_at: created_at + 3.hours)
    belongs_to!(code, user)

    expect(described_class.new(subject: user).calculate).to eq(2.hours.to_i)
  end

  it "ignores other users' receipts" do
    code = hcb_code
    attach_receipt_to(code.ledger_item, user: create(:user), created_at: created_at + 1.hour)
    belongs_to!(code, user)

    expect(described_class.new(subject: user).calculate).to be_nil
  end

  it "measures from the settled time when the transaction was never pending" do
    code = hcb_code
    attach_receipt_to(code.ledger_item, user:, created_at: created_at + 2.hours)
    belongs_to!(code, user, pending_at: nil, settled_at: created_at)

    expect(described_class.new(subject: user).calculate).to eq(2.hours.to_i)
  end

  it "ignores receipts the user uploaded for someone else's transaction" do
    mine = hcb_code
    attach_receipt_to(mine.ledger_item, user:, created_at: created_at + 1.hour)
    belongs_to!(mine, user)

    teammates = hcb_code
    attach_receipt_to(teammates.ledger_item, user:, created_at: created_at + 100.days)
    belongs_to!(teammates, create(:user))

    expect(described_class.new(subject: user).calculate).to eq(1.hour.to_i)
  end

  it "rounds to a whole integer of seconds and stores it as a JSON number" do
    first = hcb_code
    attach_receipt_to(first.ledger_item, user:, created_at: created_at + 10.seconds)
    belongs_to!(first, user)

    second = hcb_code
    attach_receipt_to(second.ledger_item, user:, created_at: created_at + 11.seconds)
    belongs_to!(second, user)

    third = hcb_code
    attach_receipt_to(third.ledger_item, user:, created_at: created_at + 11.seconds)
    belongs_to!(third, user)

    metric = described_class.from(user).reload
    expect(metric.metric).to eq(11)
    expect(metric.metric).to be_an(Integer)
  end

  it "rounds negative averages to a whole integer when receipts were uploaded before the transaction" do
    first = hcb_code
    attach_receipt_to(first.ledger_item, user:, created_at: created_at - 10.seconds)
    belongs_to!(first, user)

    second = hcb_code
    attach_receipt_to(second.ledger_item, user:, created_at: created_at - 11.seconds)
    belongs_to!(second, user)

    third = hcb_code
    attach_receipt_to(third.ledger_item, user:, created_at: created_at - 11.seconds)
    belongs_to!(third, user)

    metric = described_class.from(user).reload
    expect(metric.metric).to eq(-11)
    expect(metric.metric).to be_an(Integer)
  end
end
