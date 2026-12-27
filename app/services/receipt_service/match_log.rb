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
      "memo_declined"       => "Receipt memo declined",
      "memo_edited"         => "Receipt memo edited"
    }.freeze

    MEMO_KINDS = %w[memo_accepted memo_declined memo_edited].freeze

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
    def self.record_run!(ruby:, llm:, match:, error:, metadata:, offered_ids: [])
      receipt = Receipt.find_by(id: metadata[:call_id].to_s[CALL_ID_PATTERN, 1]) # not one of our calls, or the receipt is gone
      return if receipt.nil?

      ruby_pick_offered = ruby.ledger_item_id.nil? || offered_ids.include?(ruby.ledger_item_id)
      run = Ahoy::Event.create!(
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
          offered_ledger_item_ids: offered_ids,
          ruby_pick_offered:,
          agreed: ruby_pick_offered ? match : nil,
          error_class: error&.class&.name,
          ruby_seconds: metadata[:ruby_seconds],
          llm_seconds: metadata[:llm_seconds]
        }
      )
      if metadata[:request_id].present?
        for_receipt(receipt, NAMES.values).where("properties @> ?", { awaiting_shadow: true }.to_json).find_each do |event|
          complete_pending_event!(event, receipt, run.properties)
        end
      end
      run
    rescue => e
      # Telemetry must not fail the shadow job.
      Rails.error.report(e, context: { call_id: metadata[:call_id] }, handled: true)
      nil
    end

    def self.comparable_request?(call_id, request_id)
      return false if reversed_match_request?(call_id)

      Ahoy::Event.where(name: RUN)
                 .where("properties @> ?", { call_id:, request_id:, ruby_pick_offered: true }.to_json).exists?
    end

    def self.reversed_match_request?(request_id)
      receipt_id = request_id.to_s[CALL_ID_PATTERN, 1]
      receipt_id && reversed?(receipt_id.to_i)
    end

    # Records what someone did, and sends it to Coolhand as feedback when it says something about an LLM request: a
    # match event, once the model has answered for this receipt; a memo event, when the receipt has a suggested memo.
    # user: whoever did it (the receipt's owner
    # unless said otherwise). memo: what they wrote instead of the suggested memo (memo_edited); it goes to Coolhand
    # as the revised output and not into the event, which holds ids and nothing a person typed. Recording is
    # telemetry: it never fails what the person was doing.
    def self.record!(receipt:, kind:, ledger_item: nil, human: true, user: nil, memo: nil)
      kind = kind.to_s
      memo_event = kind.in?(MEMO_KINDS)
      local_only = !memo_event && (kind == "reversed" || reversed?(receipt.id))
      run = latest_run(receipt) unless memo_event || local_only
      if memo_event
        return unless receipt.data_extracted? && receipt.suggested_memo.present?
      elsif !local_only && run.nil? && !Flipper.enabled?(:receipt_matching_shadow, receipt.user)
        return
      end

      actor = user || receipt.user
      properties = { receipt_id: receipt.id, ledger_item_id: ledger_item&.id, human: }
      properties[:awaiting_shadow] = true unless memo_event || local_only || run
      event = Ahoy::Event.create!(name: NAMES.fetch(kind), user_id: actor.id, time: Time.current,
                                  properties:)

      if properties[:awaiting_shadow]
        # A run may have finished between the first lookup and the event insert.
        complete_pending_event!(event, receipt, latest_run(receipt))
      elsif human
        send_feedback(kind:, receipt:, run:, ledger_item:, user: actor, memo:) unless local_only
      end
      event
    rescue => e
      Rails.error.report(e, context: { receipt_id: receipt&.id, kind: }, handled: true)
      nil
    end

    def self.complete_pending_event!(event, receipt, run)
      return unless run

      event.with_lock do
        next unless event.properties["awaiting_shadow"]

        if event.properties["human"] && event.user
          ledger_item = Ledger::Item.find_by(id: event.properties["ledger_item_id"])
          send_feedback(kind: NAMES.key(event.name), receipt:, run:, ledger_item:, user: event.user)
        end
        event.update!(properties: event.properties.except("awaiting_shadow"))
      end
    end
    private_class_method :complete_pending_event!

    def self.send_feedback(**arguments)
      receipt = arguments.fetch(:receipt)
      owner = receipt.user
      if arguments.fetch(:kind).in?(MEMO_KINDS)
        return unless owner && Flipper.enabled?(:receipt_matching_shadow, owner)
      elsif reversed?(receipt.id)
        return
      end

      feedback = MatchFeedback.for(**arguments)
      Receipt::SendMatchFeedbackJob.perform_later(feedback.deep_stringify_keys.merge("receipt_owner_id" => owner.id)) if owner && feedback.present?
    end
    private_class_method :send_feedback

    # Someone used the AI memo editor. Saving the original transaction memo (for example with Escape)
    # says nothing about the suggestion.
    def self.record_memo!(ledger_item:, previous_memo:, displayed_memo:, memo:, user: nil)
      memo = memo.to_s.strip
      return if ledger_item.nil? || memo.blank? || previous_memo.present? || memo == displayed_memo.to_s.strip

      receipts = ledger_item.receipts.limit(2).to_a
      return unless receipts.one?

      receipt = receipts.first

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

    def self.reversed?(receipt_id)
      Ahoy::Event.where(name: NAMES.fetch("reversed")).where("properties @> ?", { receipt_id: }.to_json).exists?
    end
    private_class_method :reversed?

  end

end
