# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::MatchLog do
  let_it_be(:user) { create(:user) }
  let(:picked) { create(:ledger_item) } # the transaction the model picked
  let(:receipt) { create_bin_receipt(user:) }
  let!(:run) { create_match_run(receipt:, llm: picked) }

  describe ".record!" do
    it "records the event as an Ahoy event, for the person who did it, once the model has answered for the receipt" do
      other_user = create(:user)

      described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked, user: other_user)

      expect(match_events.sole).to have_attributes(name: "Receipt suggestion accepted", user_id: other_user.id)
      expect(match_events.sole.properties).to include("receipt_id" => receipt.id, "ledger_item_id" => picked.id, "human" => true)
    end

    it "defaults to the receipt's owner" do
      described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked)

      expect(match_events.sole.user_id).to eq(user.id)
    end

    it "does nothing for a receipt the model never read" do
      other_receipt = create_bin_receipt(user:)

      expect(described_class.record!(receipt: other_receipt, kind: "suggestion_accepted", ledger_item: picked)).to be_nil
      expect(match_events.count).to eq(0)
    end

    it "does nothing when the model's run failed, since there is no request to give feedback on" do
      match_runs.delete_all
      Ahoy::Event.create!(name: described_class::RUN, user_id: user.id, time: Time.current,
                          properties: { receipt_id: receipt.id, call_id: "x", request_id: nil, error_class: "Squishling::LLMError" })

      expect(described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked)).to be_nil
    end

    it "judges against the latest run that reached the model, when a later re-run failed before a request" do
      Ahoy::Event.create!(name: described_class::RUN, user_id: user.id, time: Time.current,
                          properties: { receipt_id: receipt.id, call_id: "x", request_id: nil, error_class: "Squishling::LLMError" })

      expect { described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked) }
        .to have_enqueued_job(Receipt::SendMatchFeedbackJob).with(a_hash_including("client_unique_id" => run["request_id"]))
    end

    it "never fails what the person was doing" do
      allow(Ahoy::Event).to receive(:create!).and_raise(ActiveRecord::StatementInvalid)

      expect(described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked)).to be_nil
    end

    it "sends the feedback to Coolhand in the background" do
      expect { described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked) }
        .to have_enqueued_job(Receipt::SendMatchFeedbackJob).with(a_hash_including("client_unique_id" => run["request_id"], "sentiment" => "like"))
    end

    it "sends nothing for what the system did" do
      expect { described_class.record!(receipt:, kind: "auto_attached", ledger_item: picked, human: false) }
        .not_to have_enqueued_job(Receipt::SendMatchFeedbackJob)
      expect(match_events.sole).to have_attributes(name: "Receipt auto-attached")
    end

    it "keeps post-reversal actions local even when a later shadow run has completed" do
      described_class.record!(receipt:, kind: "reversed", ledger_item: picked)
      create_match_run(receipt:, llm: picked)

      expect { described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked) }
        .not_to have_enqueued_job(Receipt::SendMatchFeedbackJob)
      expect(match_events.last).to have_attributes(name: "Receipt suggestion accepted")
      expect(match_events.last.properties).not_to have_key("awaiting_shadow")
    end

    it "keeps pending actions local when a reversal happens before the first shadow run completes" do
      match_runs.delete_all
      Flipper.enable_actor(:receipt_matching_shadow, user)
      accepted = described_class.record!(receipt:, kind: "suggestion_accepted", ledger_item: picked)
      expect(accepted.properties).to include("awaiting_shadow" => true)

      described_class.record!(receipt:, kind: "reversed", ledger_item: picked)

      expect { create_match_run(receipt:, llm: picked) }.not_to have_enqueued_job(Receipt::SendMatchFeedbackJob)
      expect(accepted.reload.properties).not_to have_key("awaiting_shadow")
    end

    it "records an event that says nothing about the model's answer, without sending feedback" do
      other = create(:ledger_item)

      expect { described_class.record!(receipt:, kind: "suggestion_ignored", ledger_item: other) }.not_to have_enqueued_job(Receipt::SendMatchFeedbackJob)
      expect(match_events.count).to eq(1)
    end
  end

  describe "memo events" do
    let(:receipt) { create_bin_receipt(user:, suggested_memo: "🏷️ Event stickers") }

    it "keeps memo text out of feedback jobs when the receipt owner is not in the cohort" do
      other_user = create(:user)
      Flipper.enable_actor(:receipt_matching_shadow, other_user)

      expect { described_class.record!(receipt:, kind: "memo_edited", ledger_item: picked, user: other_user, memo: "Stickers") }
        .not_to have_enqueued_job(Receipt::SendMatchFeedbackJob)
      expect(match_events.sole.properties).not_to have_key("memo")
    end

    it "are recorded even for a receipt no match was run for, as feedback on the extraction request" do
      Flipper.enable_actor(:receipt_matching_shadow, user)
      match_runs.delete_all

      expect { described_class.record!(receipt:, kind: "memo_accepted", ledger_item: picked) }
        .to have_enqueued_job(Receipt::SendMatchFeedbackJob).with(a_hash_including("client_unique_id" => "receipt-extract:#{receipt.id}", "sentiment" => "like"))
      expect(match_events.sole).to have_attributes(name: "Receipt memo accepted")
    end

    it "are not recorded for a receipt with no suggested memo" do
      receipt.update!(suggested_memo: nil)

      expect(described_class.record!(receipt:, kind: "memo_accepted", ledger_item: picked)).to be_nil
    end
  end

  describe ".record_memo!" do
    before { receipt.update!(receiptable: picked) }

    it "records accepting the suggestion when the memo is kept as it was" do
      receipt.update!(suggested_memo: "🏷️ Event stickers", data_extracted: true)

      described_class.record_memo!(ledger_item: picked, previous_memo: nil, displayed_memo: "STICKER MULE", memo: "🏷️ Event stickers")

      expect(match_events.sole).to have_attributes(name: "Receipt memo accepted")
    end

    it "records editing it when the memo is something else, with the user's memo" do
      Flipper.enable_actor(:receipt_matching_shadow, user)
      receipt.update!(suggested_memo: "🏷️ Event stickers", data_extracted: true)

      described_class.record_memo!(ledger_item: picked, previous_memo: nil, displayed_memo: "STICKER MULE", memo: "Stickers")

      expect(match_events.sole).to have_attributes(name: "Receipt memo edited")
      expect(match_events.sole.properties).not_to have_key("memo") # a person's text goes to Coolhand, not the event log
      expect(Receipt::SendMatchFeedbackJob).to have_been_enqueued.with(hash_including("revised_output" => "Stickers"))
    end

    it "records nothing when the memo the transaction showed is saved back as it was" do
      receipt.update!(suggested_memo: "🏷️ Event stickers", data_extracted: true)

      described_class.record_memo!(ledger_item: picked, previous_memo: nil, displayed_memo: "STICKER MULE", memo: "STICKER MULE ")

      expect(match_events.count).to eq(0)
    end

    it "records nothing when the transaction already had a memo of its own, or the memo was cleared" do
      receipt.update!(suggested_memo: "🏷️ Event stickers", data_extracted: true)

      described_class.record_memo!(ledger_item: picked, previous_memo: "Mine", displayed_memo: "Mine", memo: "Stickers")
      described_class.record_memo!(ledger_item: picked, previous_memo: nil, displayed_memo: "STICKER MULE", memo: nil)

      expect(match_events.count).to eq(0)
    end
  end

  describe ".record_run!" do
    it "never fails the call it reports on when the run can't be written" do
      allow(Ahoy::Event).to receive(:create!).and_raise(ActiveRecord::StatementInvalid)
      allow(Rails.error).to receive(:report)

      result = described_class.record_run!(ruby: Struct.new(:ledger_item_id).new(nil), llm: nil, match: nil, error: nil,
                                           metadata: { call_id: described_class.call_id_for(receipt) })

      expect(result).to be_nil
      expect(Rails.error).to have_received(:report).with(an_instance_of(ActiveRecord::StatementInvalid), hash_including(handled: true))
    end

    it "ignores a call that wasn't one of ours" do
      result = Struct.new(:ledger_item_id, :confidence).new("a", 0.5)

      expect { described_class.record_run!(ruby: result, llm: nil, match: nil, error: nil, metadata: { call_id: "someone-elses-call" }) }
        .not_to change(match_runs, :count)
    end
  end

  describe "a receipt's events" do
    it "outlive it, so a deletion is recorded once the receipt is gone" do
      receipt.destroy!

      described_class.record!(receipt:, kind: "receipt_deleted")

      expect(match_runs.count).to eq(1)
      expect(match_events.sole).to have_attributes(name: "Receipt deleted from bin", user_id: user.id)
      expect(match_events.sole.properties).to include("receipt_id" => receipt.id)
    end
  end
end
