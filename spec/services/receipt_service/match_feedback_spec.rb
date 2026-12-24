# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::MatchFeedback do
  let_it_be(:user) { create(:user) }
  let(:picked) { create(:ledger_item) } # the transaction the model picked
  let_it_be(:other) { create(:ledger_item) }
  let(:receipt) { create_bin_receipt(user:) }
  let(:run) { create_match_run(receipt:, llm: picked, offered: [picked, other]) }

  def feedback_for(kind, ledger_item: nil, run: self.run, memo: nil)
    described_class.for(kind:, receipt:, run:, ledger_item:, user:, memo:)
  end

  describe "on the model's answer" do
    %w[suggestion_accepted manually_linked].each do |kind|
      it "likes it when the person chose what the model picked (#{kind})" do
        expect(feedback_for(kind, ledger_item: picked)).to include(client_unique_id: run["request_id"], sentiment: "like", creator_type: "human",
                                                                   creator_unique_id: "hcb-user:#{user.hashid}")
      end

      it "does not correct the model with an unoffered charge (#{kind})" do
        out_of_window = create_match_run(receipt:, llm: picked, offered: [picked])

        expect(feedback_for(kind, ledger_item: other, run: out_of_window)).to be_nil
      end
    end

    it "dislikes it, with the person's choice as the revised output, when they chose another transaction" do
      feedback = feedback_for("manually_linked", ledger_item: other)

      expect(feedback).to include(client_unique_id: run["request_id"], sentiment: "dislike")
      expect(JSON.parse(feedback[:revised_output])).to include("ledger_item_id" => other.public_id)
    end

    it "is neutral about a model that picked none when the person attached it themselves" do
      none = create_match_run(receipt:, llm: nil, offered: [other])

      expect(feedback_for("manually_linked", ledger_item: other, run: none)).to include(sentiment: "neutral", revised_output: a_string_including(other.public_id))
    end

    %w[suggestion_ignored reversed].each do |kind|
      it "dislikes it when the person undid or ignored the transaction it picked (#{kind})" do
        expect(feedback_for(kind, ledger_item: picked)).to include(sentiment: "dislike")
      end

      it "says nothing when the transaction wasn't the model's pick (#{kind})" do
        expect(feedback_for(kind, ledger_item: other)).to be_nil
      end
    end

    it "is neutral about a deleted receipt regardless of the model's pick" do
      expect(feedback_for("receipt_deleted")).to include(sentiment: "neutral")

      none = create_match_run(receipt:, llm: nil)
      expect(feedback_for("receipt_deleted", run: none)).to include(sentiment: "neutral")
    end

    it "says nothing when there is no run to give feedback on" do
      expect(feedback_for("suggestion_accepted", ledger_item: picked, run: nil)).to be_nil
    end
  end

  describe "on the suggested memo" do
    it "dislikes an explicitly declined memo, on the extraction request" do
      expect(feedback_for("memo_declined", ledger_item: picked))
        .to include(client_unique_id: "receipt-extract:#{receipt.id}", sentiment: "dislike")
    end

    let(:receipt) { create_bin_receipt(user:, suggested_memo: "🏷️ Event stickers") }

    it "likes a memo that was kept, on the extraction request" do
      expect(feedback_for("memo_accepted", ledger_item: picked))
        .to include(client_unique_id: "receipt-extract:#{receipt.id}", sentiment: "like")
    end

    it "dislikes a memo that was edited, with the user's memo as the revised output" do
      expect(feedback_for("memo_edited", ledger_item: picked, memo: "Stickers for the hackathon"))
        .to include(client_unique_id: "receipt-extract:#{receipt.id}", sentiment: "dislike", revised_output: "Stickers for the hackathon")
    end
  end
end
