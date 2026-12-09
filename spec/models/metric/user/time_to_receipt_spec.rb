# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::TimeToReceipt do
  let(:user) { create(:user) }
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
    create(:canonical_pending_transaction).local_hcb_code.reload.tap do |code|
      code.update_column(:created_at, created_at)
    end
  end

  # A ledger item works out its author from its linked object whenever it
  # changes (attaching a receipt included), so set it once the receipts are on.
  def belongs_to!(code, author)
    code.ledger_item.update_column(:author_id, author.id)
  end

  # Receipts are attached to the ledger item (#14106); the time is measured
  # from the HCB code's creation.
  it "averages the time from the HCB code's creation to each receipt on its ledger item" do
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

  it "ignores receipts the user uploaded for someone else's transaction" do
    mine = hcb_code
    attach_receipt_to(mine.ledger_item, user:, created_at: created_at + 1.hour)
    belongs_to!(mine, user)

    teammates = hcb_code
    attach_receipt_to(teammates.ledger_item, user:, created_at: created_at + 365.days)
    belongs_to!(teammates, create(:user))

    expect(described_class.new(subject: user).calculate).to eq(1.hour.to_i)
  end
end
