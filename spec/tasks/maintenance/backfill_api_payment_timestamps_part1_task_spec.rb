# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillApiPaymentTimestampsPart1Task, versioning: true do
  include ActiveSupport::Testing::TimeHelpers

  let_it_be(:event) { create(:event, :with_positive_balance) }

  let(:start) { Time.zone.local(2026, 1, 1, 12) }
  let(:blank_columns) do
    {
      "Disbursement"  => %i[scheduled_at deposited_at rejected_at errored_at],
      "AchTransfer"   => %i[approved_at rejected_at scheduled_at in_transit_at deposited_at failed_at returned_at resent_at],
      "IncreaseCheck" => %i[sent_at completed_at rejected_at failed_at returned_at canceled_at],
    }
  end

  # Puts a record through one change a day, then blanks the columns as if it
  # had all happened before they existed.
  def legacy(record, *changes)
    changes.each_with_index { |change, index| travel_to(start + index.days) { record.update!(change) } }
    record.update_columns(blank_columns.fetch(record.class.name).index_with(nil))
    record
  end

  def create_check
    IncreaseCheck.create!(
      event:,
      amount: 10_00,
      memo: "Venue deposit",
      payment_for: "Venue deposit",
      recipient_name: "Recipient",
      recipient_email: "recipient@example.com",
      address_line1: "1 Main St",
      address_city: "City",
      address_state: "CA",
      address_zip: "94000"
    )
  end

  def backfill(record)
    described_class.new.process(record.class.find(record.id))
    record.reload
  end

  it "runs over one model at a time" do
    transfer = create(:ach_transfer, event:)

    expect(described_class.new.tap { |task| task.model = "AchTransfer" }.collection).to contain_exactly(transfer)
    expect(described_class.new.tap { |task| task.model = "User" }).not_to be_valid
  end

  it "fills a transfer's times from its versions" do
    disbursement = legacy(create(:disbursement), { aasm_state: "scheduled" }, { aasm_state: "pending" }, { aasm_state: "in_transit" }, { aasm_state: "deposited" })

    expect(backfill(disbursement)).to have_attributes(scheduled_at: start, deposited_at: start + 3.days, canceled_at: nil)
  end

  it "leaves an old rejected transfer a rejection" do
    disbursement = legacy(create(:disbursement), { aasm_state: "scheduled" }, { aasm_state: "rejected" })

    expect(backfill(disbursement)).to have_attributes(rejected_at: start + 1.day, canceled_at: nil, pending_at: nil)
  end

  it "fills an ACH transfer's times from its versions" do
    transfer = legacy(create(:ach_transfer, event:), { aasm_state: "scheduled" }, { aasm_state: "in_transit" }, { aasm_state: "deposited" })

    expect(backfill(transfer)).to have_attributes(
      approved_at: start, scheduled_at: start, in_transit_at: start + 1.day, deposited_at: start + 2.days, resent_at: nil, returned_at: nil
    )
  end

  it "keeps the later send of a resent ACH transfer" do
    transfer = legacy(create(:ach_transfer, event:), { aasm_state: "in_transit" }, { aasm_state: "deposited" }, { aasm_state: "in_transit" })

    expect(backfill(transfer)).to have_attributes(approved_at: start, in_transit_at: start + 2.days, resent_at: start + 2.days)
  end

  it "counts an old failed ACH transfer as returned" do
    transfer = legacy(create(:ach_transfer, event:), { aasm_state: "in_transit" }, { aasm_state: "failed" })

    expect(backfill(transfer)).to have_attributes(failed_at: start + 1.day, returned_at: start + 1.day)
  end

  it "doesn't count a failure saved since as returned" do
    transfer = create(:ach_transfer, event:)
    transfer.mark_in_transit!
    transfer.mark_failed!(reason: "Transfer canceled by sender", returned: false)

    expect { backfill(transfer) }.not_to(change { transfer.reload.returned_at })
  end

  it "fills a check's times from the statuses it went through" do
    check = legacy(create_check, { column_id: "chkt_1234", column_status: "issued" }, { aasm_state: "approved" }, { column_status: "pending_deposit" }, { column_status: "settled" })

    expect(backfill(check)).to have_attributes(sent_at: start + 1.day, completed_at: start + 3.days, canceled_at: nil)
  end

  it "falls back to updated_at for the current state only" do
    transfer = create(:ach_transfer, event:)
    check = create_check
    updated_at = start
    transfer.update_columns(aasm_state: "deposited", updated_at:)
    check.update_columns(aasm_state: "approved", increase_status: "deposited", updated_at:)
    [transfer, check].each { |record| record.versions.destroy_all }

    expect(backfill(transfer)).to have_attributes(deposited_at: updated_at, in_transit_at: nil, approved_at: nil)
    expect(backfill(check)).to have_attributes(completed_at: updated_at, sent_at: nil)
  end

  it "changes nothing on a second run, nor updated_at" do
    transfer = legacy(create(:ach_transfer, event:), { aasm_state: "in_transit" }, { aasm_state: "failed" })

    expect { backfill(transfer) }.not_to(change { transfer.reload.updated_at })
    expect { backfill(transfer) }.not_to(change { transfer.reload.attributes })
  end

  it "counts what's still missing" do
    disbursement = legacy(create(:disbursement), { aasm_state: "rejected" })
    transfer = legacy(create(:ach_transfer, event:), { aasm_state: "in_transit" }, { aasm_state: "failed" })
    check = legacy(create_check, { column_id: "chkt_1234", column_status: "stopped" }, { aasm_state: "approved" })

    counts = described_class.missing_counts
    expect(counts["Disbursement"]).to include("rejected" => 1, "deposited" => 0)
    expect(counts["AchTransfer"]).to include("failed" => 1, "deposited" => 0)
    expect(counts["IncreaseCheck"]).to eq(canceled_at: 1)

    [disbursement, transfer, check].each { |record| backfill(record) }

    expect(described_class.missing_counts.values.flat_map(&:values)).to all(eq(0))
  end
end
