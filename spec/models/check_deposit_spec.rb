# frozen_string_literal: true

require "rails_helper"

RSpec.describe CheckDeposit do
  describe "#state and #state_text" do
    let(:check_deposit) do
      deposit = CheckDeposit.create!(
        event: create(:event),
        created_by: create(:user),
        amount_cents: 25_00,
        front: { io: file_fixture("receipt.png").open, filename: "front.png", content_type: "image/png" },
        back: { io: file_fixture("receipt.png").open, filename: "back.png", content_type: "image/png" }
      )
      deposit.update!(status: :submitted, column_id: "chkd_123")
      deposit.reload
    end

    def settle!(deposit, ledger_item: nil)
      ct = create(:canonical_transaction, amount_cents: deposit.amount_cents, ledger_item:)
      ct.update_columns(hcb_code: deposit.hcb_code)
      ledger_item&.map!
    end

    def state_from_hcb_code(deposit)
      fresh = CheckDeposit.find(deposit.id)
      fresh.define_singleton_method(:ledger_item) { nil }
      [fresh.state, fresh.state_text]
    end

    def state(deposit)
      fresh = CheckDeposit.find(deposit.id)
      [fresh.state, fresh.state_text]
    end

    it "matches the HCB code lookup when the ledger item has no settled transaction" do
      expect(check_deposit.ledger_item).to be_present

      expect(state(check_deposit)).to eq([:info, "Submitted"])
      expect(state(check_deposit)).to eq(state_from_hcb_code(check_deposit))
    end

    it "matches the HCB code lookup once the ledger item has a settled transaction" do
      settle!(check_deposit, ledger_item: check_deposit.ledger_item)

      expect(state(check_deposit)).to eq([:success, "Deposited"])
      expect(state(check_deposit)).to eq(state_from_hcb_code(check_deposit))
    end

    it "falls back to the HCB code without a ledger item" do
      check_deposit.ledger_item.update_columns(linked_object_id: nil, linked_object_type: nil)
      expect(CheckDeposit.find(check_deposit.id).ledger_item).to be_nil

      expect(state(check_deposit)).to eq([:info, "Submitted"])

      settle!(check_deposit)

      expect(state(check_deposit)).to eq([:success, "Deposited"])
    end
  end

  describe "status timestamps" do
    let(:check_deposit) { create(:check_deposit) }

    before { freeze_time }

    it "leaves them empty until the deposit goes to the bank" do
      check_deposit.update!(status: :manual_submission_required)

      expect(check_deposit.reload).to have_attributes(sent_at: nil, completed_at: nil, rejected_at: nil, failed_at: nil, returned_at: nil)
    end

    it "records each status as the deposit reaches it" do
      check_deposit.update!(status: :submitted, column_id: "chkd_123")
      travel 1.day
      check_deposit.update!(status: :deposited)
      travel 1.day
      check_deposit.update!(status: :returned)

      expect(check_deposit.reload).to have_attributes(sent_at: 2.days.ago, completed_at: 1.day.ago, returned_at: Time.current)
    end

    it "records a rejection before the deposit was sent" do
      check_deposit.update!(status: :rejected)

      expect(check_deposit.reload).to have_attributes(rejected_at: Time.current, failed_at: nil)
    end

    it "records a rejection after the deposit was sent as a failure" do
      check_deposit.update!(status: :submitted, column_id: "chkd_123")
      check_deposit.update!(status: :rejected)

      expect(check_deposit.reload).to have_attributes(rejected_at: nil, failed_at: Time.current)
    end

    it "doesn't move a time when something else changes" do
      check_deposit.update!(status: :submitted, column_id: "chkd_123")
      travel 1.day
      check_deposit.update!(amount_cents: 30_00)

      expect(check_deposit.reload.sent_at).to eq(1.day.ago)
    end
  end
end
