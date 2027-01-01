# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillApiPaymentTimestampsPart2Task, versioning: true do
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let(:created_at) { Time.zone.local(2026, 1, 1, 12) }

  before { allow(ColumnService).to receive(:get).and_return("country_code" => "DE") }

  def clear_timestamps(record)
    columns = record.is_a?(CheckDeposit) ? %i[sent_at completed_at rejected_at failed_at returned_at] : %i[deposited_at rejected_at failed_at]
    record.update_columns(columns.index_with(nil))
  end

  # Saves past validation, as the factory does
  def move_paypal_transfer(transfer, event_name)
    transfer.public_send(event_name)
    transfer.save!(validate: false)
  end

  def run_task
    described_class.collection.each { |row| described_class.process(row) }
  end

  it "collects every row past its first state, across the four models" do
    wire = create(:wire, event:).tap(&:mark_approved!)
    wise_transfer = create(:wise_transfer, event:).tap(&:mark_approved!)
    paypal_transfer = create(:paypal_transfer, event:).tap { |transfer| move_paypal_transfer(transfer, :mark_rejected) }
    check_deposit = create(:check_deposit, event:).tap { |deposit| deposit.update!(status: :submitted) }
    create(:wire, event:)
    create(:wise_transfer, event:)
    create(:paypal_transfer, event:)
    create(:check_deposit, event:).update!(status: :manual_submission_required)

    expect(described_class.collection).to eq(
      [["Wire", wire.id], ["WiseTransfer", wise_transfer.id], ["PaypalTransfer", paypal_transfer.id], ["CheckDeposit", check_deposit.id]]
    )
  end

  it "fills each state a wire reached from its versions, without touching updated_at" do
    wire = create(:wire, event:)
    travel_to(created_at + 1.day) { wire.mark_approved! }
    travel_to(created_at + 2.days) { wire.mark_deposited! }
    travel_to(created_at + 3.days) { wire.mark_failed!("Account closed") }
    clear_timestamps(wire)
    updated_at = wire.reload.updated_at

    run_task

    expect(wire.reload).to have_attributes(
      deposited_at: created_at + 2.days, failed_at: created_at + 3.days, rejected_at: nil, updated_at:
    )
  end

  it "falls back to updated_at for the state a row is in, and only that one" do
    wire = create(:wire, event:)
    wire.mark_approved!
    wire.mark_deposited!
    wire.mark_failed!("Account closed")
    wire.versions.destroy_all
    clear_timestamps(wire)
    wire.update_columns(updated_at: created_at)

    run_task

    expect(wire.reload).to have_attributes(failed_at: created_at, deposited_at: nil)
  end

  it "never marks an old rejection as canceled" do
    wise_transfer = create(:wise_transfer, event:)
    wise_transfer.mark_approved!
    travel_to(created_at) { wise_transfer.mark_rejected! }
    clear_timestamps(wise_transfer)
    wise_transfer.update_columns(canceled_at: nil)

    run_task

    expect(wise_transfer.reload).to have_attributes(rejected_at: created_at, canceled_at: nil)
  end

  it "fills a PayPal transfer's failure" do
    paypal_transfer = create(:paypal_transfer, event:)
    travel_to(created_at) { move_paypal_transfer(paypal_transfer, :mark_failed) }
    clear_timestamps(paypal_transfer)

    run_task

    expect(paypal_transfer.reload.failed_at).to eq(created_at)
  end

  it "fills a check deposit's states, telling a rejection after sending from one before" do
    returned = create(:check_deposit, event:)
    travel_to(created_at + 1.day) { returned.update!(status: :submitted, column_id: "chkd_1") }
    travel_to(created_at + 2.days) { returned.update!(status: :deposited) }
    travel_to(created_at + 3.days) { returned.update!(status: :returned) }
    failed = create(:check_deposit, event:)
    travel_to(created_at + 1.day) { failed.update!(status: :submitted, column_id: "chkd_2") }
    travel_to(created_at + 2.days) { failed.update!(status: :rejected) }
    rejected = create(:check_deposit, event:)
    travel_to(created_at + 1.day) { rejected.update!(status: :rejected) }
    [returned, failed, rejected].each { |deposit| clear_timestamps(deposit) }

    run_task

    expect(returned.reload).to have_attributes(
      sent_at: created_at + 1.day, completed_at: created_at + 2.days, returned_at: created_at + 3.days
    )
    expect(failed.reload).to have_attributes(sent_at: created_at + 1.day, failed_at: created_at + 2.days, rejected_at: nil)
    expect(rejected.reload).to have_attributes(rejected_at: created_at + 1.day, failed_at: nil)
  end

  it "keeps times that are already there, so it can run again" do
    wire = create(:wire, event:)
    wire.mark_rejected!
    wire.update_columns(rejected_at: created_at)

    2.times { run_task }

    expect(wire.reload.rejected_at).to eq(created_at)
  end
end
