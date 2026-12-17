# frozen_string_literal: true

module ReceiptService
  # Reads a receipt's text (OCR, or the file's own) into FEATURES and a suggested memo, with an LLM, and saves them on
  # the receipt. This reading is the baseline that ReceiptService::Match's model is measured against, so the prompt,
  # model and request below are kept as they were, apart from features added since (invoice_number, which the
  # matcher doesn't read). See dev-docs/guides/receipt_matching.md.
  class Extract
    # What each feature of a receipt means. PROMPT lists all of them, and the matcher's purpose (Match) the ones
    # its model reads to match, so the guidance is the same words in both.
    FEATURES = {
      subtotal_amount_cents: nil,
      total_amount_cents: "the amount likely to be charged to a credit card",
      currency: "3-digit ISO 4217 currency code",
      card_last_four: nil,
      date: "in the format of YYYY-MM-DD",
      merchant_url: "URL for merchant's primary website including https, if available",
      merchant_name: "short recognizable concise common name without identifiers or order numbers",
      merchant_zip_code: "if available",
      invoice_number: "the invoice number as printed on the receipt, if available",
      transaction_memo: "a good memo includes quantity (if it's more than one), the item(s) purchased, and the merchant. pretend someone will use the memos in the sentence, \"In this transaction, I purchased (a) <memo>\" where <memo> is what you generate. some good examples are \"🏷️ 5,000 Event stickers from StickerMule\", \"💧 Office water supply from Culligan\", \"🔌 USB-C cable for MacBook\", \"💾 10 Airtable team seats for December\", and \"🚕 Uber to SFO Airport\". avoid generic quantifiers like \"multiple\", \"many\", or \"assorted\", using improper capitalization, unnecessarily verbose descriptions, addresses, and transaction/merchant/order IDs. Ensure memos are less than 60 characters."
    }.freeze

    # The system prompt for reading a receipt's text. Don't change it (or MODEL, or how .features asks) beyond
    # adding a feature to read: this is the baseline the squished matcher (Match) is measured against, and a new
    # line here can shift how the other features are read. Coolhand tracks each change as a new version of the
    # prompt, so baseline results are compared within a version.
    PROMPT = [
      "You are a helpful assistant that extracts important features from receipts. You must extract the following features in JSON format:",
      FEATURES.map { |name, guidance| guidance ? "#{name} // #{guidance}" : name.to_s }.join("\n"),
      "If you can't extract a feature, or if you can't find any features, return null for the respective keys."
    ].join("\n\n").concat("\n").freeze

    MODEL = "gpt-5.6-luna"

    def initialize(receipt:)
      @receipt = receipt.reload
    end

    def run!
      return @receipt if @receipt.data_extracted?

      # this line acts as a rate limit of sort.
      # see https://github.com/hackclub/hcb/issues/7167.
      return if @receipt.user.receipts.where(created_at: 1.hour.ago, data_extracted: true).count > 50 ||
                (@receipt.receiptable.present? && @receipt.receiptable.receipts.where(data_extracted: true).count > 5)

      @textual_content = @receipt.textual_content || @receipt.extract_textual_content![:text]
      if @textual_content.blank?
        @receipt.update(data_extracted: true)
        return
      end

      extracted = self.class.features(@receipt, @textual_content)

      return if extracted.nil?

      # the OpenAI request above can take a while; the receipt (or its file)
      # may have been deleted in the meantime, e.g. the user removed it from
      # the receipt bin. re-check freshness before persisting to avoid a
      # RecordInvalid on the "file can't be blank" validation.
      @receipt = Receipt.find_by(id: @receipt.id)
      return if @receipt.nil? || !@receipt.file.attached?

      extracted[:textual_content] = @receipt.textual_content

      data = OpenStruct.new(extracted) # Protection against missing keys

      @receipt.update!(
        suggested_memo: data.transaction_memo,
        extracted_subtotal_amount_cents: data.subtotal_amount_cents&.to_i,
        extracted_total_amount_cents: data.total_amount_cents&.to_i,
        extracted_currency: data.currency&.upcase,
        extracted_card_last4: data.card_last_four,
        extracted_date: begin
          data.date&.to_date
        rescue Date::Error
          nil
        end,
        extracted_merchant_name: data.merchant_name,
        extracted_merchant_url: data.merchant_url,
        extracted_merchant_zip_code: data.merchant_zip_code,
        extracted_invoice_number: data.invoice_number&.to_s.presence,
        data_extracted: true
      )


      # Offer the suggested memo on whichever transaction page is open. The
      # stream is keyed on the ledger item, which owns the receipts; the HCB
      # code page's heading listens on the same stream for its own target.
      # Through Turbo::StreamsChannel rather than the model so Turbo doesn't
      # inject a model-named local that the partials' strict locals would reject.
      if (ledger_item = @receipt.receiptable).is_a?(::Ledger::Item)
        Turbo::StreamsChannel.broadcast_action_later_to(
          [ledger_item, "ai_memo"],
          action: :replace,
          target: ActionView::RecordIdentifier.dom_id(ledger_item, :ai_memo),
          partial: "ledger/items/memo/ai",
          locals: { item: ledger_item }
        )

        if (hcb_code = ledger_item.hcb_code).present?
          Turbo::StreamsChannel.broadcast_action_later_to(
            [ledger_item, "ai_memo"],
            action: :replace,
            target: "ai_memo",
            partial: "hcb_codes/memo/ai",
            locals: { hcb_code: }
          )
        end
      end

      unless @receipt.receiptable
        @receipt.broadcast_replace_to(
          [@receipt.user, :receipt_bin],
          target: nil,
          targets: "div[data-extracted-data-for='#{@receipt.id}']",
          partial: "receipts/extracted",
          locals: { receipt: @receipt, current_user: @receipt.user }
        )
      end

      @receipt
    end

    # The Coolhand client_unique_id of the request that read a receipt (.features), which feedback on its
    # suggested memo names (see ReceiptService::MatchFeedback). A job retry can repeat this ID.
    def self.client_id(receipt)
      "receipt-extract:#{receipt.id}"
    end

    # The baseline's reading of a receipt: its text into FEATURES, as JSON, by MODEL. It's done as it
    # always was (the same model, prompt, truncation and parsing, no schema, no retries) so the baseline stays
    # comparable; only the transport is RubyLLM, pinned to the same request (chat completions, a system message).
    # Returns the features, or nil when the model's answer isn't JSON. Named in Coolhand after the receipt, so
    # feedback on its suggested memo can find it.
    def self.features(receipt, text)
      context = RubyLLM.context do |config|
        config.openai_api_key = Credentials.fetch(:OPENAI, :RECEIPT_EXTRACTION)
        config.openai_use_system_role = true
        config.max_retries = 0
        config.request_timeout = 60
      end
      chat = context.chat(model: MODEL, provider: :openai, protocol: :chat_completions).with_instructions(PROMPT)

      prompt = text.truncate(80_000, omission: "...#{text.last(40_000)}")
      response = if receipt.user && Flipper.enabled?(:receipt_matching_shadow, receipt.user)
                   with_capture(receipt) { chat.ask(prompt) }
                 else
                   chat.ask(prompt)
                 end

      ai_response = response.content
      if ai_response.starts_with?("```json") && ai_response.ends_with?("```")
        ai_response = ai_response[7..-4]
      end

      begin
        JSON.parse(ai_response).yield_self { |r| r.is_a?(Array) ? r.first : r }.with_indifferent_access # JSON given by ChatGPT, may fail. The `yield_self` handles ChatGPT returning an array.
      rescue JSON::ParserError
        nil
      end
    end

    def self.with_capture(receipt, &)
      Coolhand.with_context(
        reporter: "hcb",
        workload: { key: "ReceiptService::Extract.features", name: "ReceiptService::Extract.features",
                    description: "Reads a receipt's text into structured features and a suggested memo"
},
        template: { key: "ReceiptService::Extract.features/chat", name: "ReceiptService::Extract.features · chat" },
        client_unique_id: client_id(receipt)
      ) do
        Coolhand.with_capture(&)
      end
    end
    private_class_method :with_capture

  end
end
