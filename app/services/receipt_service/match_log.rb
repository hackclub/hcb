# frozen_string_literal: true

module ReceiptService
  # What happens around receipt matching, kept as Ahoy events (HCB's generic event log, see
  # config/initializers/ahoy.rb): each shadow run of ReceiptService::Match, and what people do with a suggestion.
  # The human ones are also sent to Coolhand as feedback on the LLM request they say something about (see MatchFeedback
  # and Receipt::SendMatchFeedbackJob). The events are the ground truth for evaluating matching, so they outlive the
  # receipt: a receipt deleted from the bin is a data point about the match (see receipt_deleted), not one to erase.
  module MatchLog
    RUN = "Receipt match run"

    NAMES = {
      "suggestion_accepted" => "Receipt suggestion accepted",
      "suggestion_ignored"  => "Receipt suggestion ignored",
      "reversed"            => "Receipt match reversed",
      "manually_linked"     => "Receipt manually linked",
      "receipt_deleted"     => "Receipt deleted from bin",
      "auto_attached"       => "Receipt auto-attached",
      "memo_accepted"       => "Receipt memo accepted",
      "memo_edited"         => "Receipt memo edited"
    }.freeze

    MEMO_KINDS = %w[memo_accepted memo_edited].freeze

    CALL_ID_PATTERN = /\Areceipt-match:(\d+):/

    # The id for a receipt's call to ReceiptService::Match (the `call_id:` it declares). It goes to Coolhand and to
    # outer-loop agents, so it holds the receipt's id and nothing personal. The uuid keeps a retried job's call apart from
    # the first.
    def self.call_id_for(receipt)
      "receipt-match:#{receipt.id}:#{SecureRandom.uuid}"
    end

    # The apprentice report hook (see ReceiptService::Match). It runs when a shadow run ends, successfully or not,
    # and records what each path picked (as ledger item public ids, which is how candidates are named to the model) and the
    # Coolhand request id that feedback names.
    def self.record_run!(ruby:, llm:, match:, error:, metadata:)
      receipt = Receipt.find_by(id: metadata[:call_id].to_s[CALL_ID_PATTERN, 1]) # not one of our calls, or the receipt is gone
      return if receipt.nil?

      Ahoy::Event.create!(
        name: RUN,
        user_id: receipt.user_id,
        time: Time.current,
        properties: {
          receipt_id: receipt.id,
          call_id: metadata[:call_id],
          request_id: metadata[:request_id],
          model: metadata[:model],
          ruby_ledger_item_id: ruby.ledger_item_id,
          llm_ledger_item_id: llm&.ledger_item_id,
          agreed: match,
          error_class: error&.class&.name,
          ruby_seconds: metadata[:ruby_seconds],
          llm_seconds: metadata[:llm_seconds]
        }
      )
    rescue => e
      # Telemetry, and on the inline runner this hook is part of the call: it must not fail the suggestion.
      Rails.error.report(e, context: { call_id: metadata[:call_id] }, handled: true)
      nil
    end

    # Records what someone did, and sends it to Coolhand as feedback when it says something about an LLM request: a
    # match event, when the model has answered for this receipt; a memo event, when the receipt has a suggested memo.
    # Otherwise it does nothing, so callers can call it unconditionally. user: whoever did it (the receipt's owner
    # unless said otherwise). memo: what they wrote instead of the suggested memo (memo_edited); it goes to Coolhand
    # as the revised output and not into the event, which holds ids and nothing a person typed. Recording is
    # telemetry: it never fails what the person was doing.
    def self.record!(receipt:, kind:, ledger_item: nil, human: true, user: nil, memo: nil)
      kind = kind.to_s
      run = latest_run(receipt)
      if kind.in?(MEMO_KINDS)
        return unless receipt.data_extracted? && receipt.suggested_memo.present?
      elsif run.nil?
        return
      end

      actor = user || receipt.user
      event = Ahoy::Event.create!(name: NAMES.fetch(kind), user_id: actor.id, time: Time.current,
                                  properties: { receipt_id: receipt.id, ledger_item_id: ledger_item&.id, human: })

      # The job is given the feedback itself rather than found from the event: a deletion is recorded once its receipt
      # is gone, so there would be no receipt to build it from later.
      feedback = MatchFeedback.for(kind:, receipt:, run:, ledger_item:, user: actor, memo:)
      Receipt::SendMatchFeedbackJob.perform_later(feedback.deep_stringify_keys) if human && feedback.present?
      event
    rescue => e
      Rails.error.report(e, context: { receipt_id: receipt&.id, kind: }, handled: true)
      nil
    end

    # Someone saved a memo on a transaction. If a receipt had suggested one and none was in use yet (the AI memo icon
    # was showing), saving the suggestion is accepting it, and saving a memo of their own is turning it down. Saving
    # back the memo the form showed (displayed_memo: clicking in and out, or Escape on the HCB code form) says nothing
    # about the suggestion and isn't recorded.
    def self.record_memo!(ledger_item:, previous_memo:, displayed_memo:, memo:, user: nil)
      memo = memo.to_s.strip
      return if ledger_item.nil? || memo.blank? || previous_memo.present? || memo == displayed_memo.to_s.strip

      receipt = ledger_item.receipts.where.not(suggested_memo: [nil, ""]).order(:id).last
      return if receipt.nil?

      if memo == receipt.suggested_memo
        record!(receipt:, kind: "memo_accepted", ledger_item:, user:)
      else
        record!(receipt:, kind: "memo_edited", ledger_item:, user:, memo:)
      end
    rescue => e
      Rails.error.report(e, context: { ledger_item_id: ledger_item&.id }, handled: true)
      nil
    end

    # The properties of the receipt's latest shadow run that reached the model (so there is a request to give feedback
    # on), or nil. A later run that failed before a request, as a re-suggestion can on a transient LLM error, doesn't
    # hide it: what the person does is still feedback on the answer the model gave.
    def self.latest_run(receipt)
      for_receipt(receipt, RUN).where("properties ->> 'request_id' IS NOT NULL").order(:id).last&.properties
    end

    def self.for_receipt(receipt, names)
      Ahoy::Event.where(name: names).where("properties @> ?", { receipt_id: receipt.id }.to_json)
    end
    private_class_method :for_receipt

  end

end
