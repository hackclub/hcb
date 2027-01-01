# frozen_string_literal: true

require "rails_helper"

RSpec.describe Column::WebhooksController do
  let_it_be(:event) { create(:event, :with_positive_balance) }

  # The signature has nothing to do with what each event does.
  before { allow(controller).to receive(:verify_signature) }

  def deliver(type, data)
    post(:webhook, params: { type:, data: }, as: :json)
  end

  describe "outgoing ACH transfers" do
    let(:ach_transfer) { create(:ach_transfer, event:, aasm_state: :in_transit, column_id: "acht_1234") }

    it "records a returned transfer as returned, with the bank's reason" do
      deliver("ach.outgoing_transfer.returned", { id: ach_transfer.column_id, return_details: [{ description: "No Account (trace #: 123)" }] })

      expect(ach_transfer.reload).to be_failed
      expect(ach_transfer).to have_attributes(returned_at: be_present, return_reason: "No Account")
    end

    it "records a canceled transfer as failed, not returned" do
      deliver("ach.outgoing_transfer.canceled", { id: ach_transfer.column_id })

      expect(ach_transfer.reload).to be_failed
      expect(ach_transfer).to have_attributes(returned_at: nil, return_reason: "Transfer canceled by sender")
    end
  end

  it "records when a check is stopped, keeping who asked for it" do
    canceler = create(:user)
    check = IncreaseCheck.create!(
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
    check.update!(aasm_state: :approved, column_id: "chkt_1234", column_status: "pending_stop", canceled_by: canceler)

    deliver("check.incoming_debit.stopped", { id: check.column_id, status: "stopped", check_number: "1001", delivery_status: "delivered" })

    expect(check.reload).to have_attributes(column_status: "stopped", canceled_at: be_present, canceled_by: canceler)
  end
end
