# frozen_string_literal: true

module ReceiptService
  # The Coolhand feedback for something a person did (see MatchLog), as the attributes of
  # Coolhand.feedback_service.create_feedback. The feedback is about the model's answer: "like" when the person's
  # choice is what the model picked, "dislike" with the person's choice as the revised output when it isn't. Ignoring
  # is only a weak negative, and only for the very transaction the model picked.
  module MatchFeedback

    # Nil when the event says nothing about an LLM request (an ignored suggestion that wasn't the model's, say).
    # memo: what the person wrote (memo_edited), sent as the revised output.
    def self.for(kind:, receipt:, run:, ledger_item:, user:, memo: nil)
      attributes = if kind.in?(MatchLog::MEMO_KINDS)
                     memo_feedback(kind, receipt, memo)
                   else
                     match(kind, run, ledger_item)
                   end
      attributes&.merge(creator_type: "human", creator_unique_id: "hcb-user:#{user.hashid}")
    end

    def self.memo_feedback(kind, receipt, memo)
      base = { client_unique_id: ReceiptService::Extract.client_id(receipt) }
      case kind
      when "memo_accepted"
        base.merge(sentiment: "like", explanation: "The user kept the suggested memo as it was.")
      when "memo_declined"
        base.merge(sentiment: "dislike", explanation: "The user accepted the pairing without its suggested memo.")
      when "memo_edited"
        base.merge(sentiment: "dislike", explanation: "The user wrote their own memo instead of the suggested one.", revised_output: memo)
      end
    end
    private_class_method :memo_feedback

    def self.match(kind, run, ledger_item)
      return if run.nil? || run["request_id"].nil?

      chosen = ledger_item&.public_id
      picked = run["llm_ledger_item_id"]
      base = { client_unique_id: run["request_id"] }

      case kind
      when "suggestion_accepted", "manually_linked"
        how = kind == "manually_linked" ? "attached the receipt to this transaction" : "accepted the suggestion for this transaction"
        return if chosen.nil?

        if picked == chosen
          base.merge(sentiment: "like", explanation: "The user #{how}, which is what the model picked.")
        else
          return unless Array(run["offered_ledger_item_ids"]).include?(chosen)

          base.merge(sentiment: picked.nil? ? "neutral" : "dislike",
                     explanation: "The user #{how}; the model #{picked.nil? ? 'picked none' : 'picked a different one'}.",
                     revised_output: JSON.generate(ledger_item_id: chosen, confidence: 1.0, rationale: nil))
        end
      when "suggestion_ignored"
        base.merge(sentiment: "dislike", explanation: "The user ignored the suggestion for the transaction the model picked.") if picked.present? && picked == chosen
      when "reversed"
        base.merge(sentiment: "dislike", explanation: "The user undid the match to the transaction the model picked.") if picked.present? && picked == chosen
      when "receipt_deleted"
        base.merge(sentiment: "neutral", explanation: "The user deleted the receipt from their bin.")
      end
    end
    private_class_method :match

  end

end
