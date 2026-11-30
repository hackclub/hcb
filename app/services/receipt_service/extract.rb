# frozen_string_literal: true

module ReceiptService
  class Extract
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
      if @textual_content.nil?
        @receipt.update(data_extracted: true)
        return
      end

      extracted = ReceiptService::Match.extract_features(@receipt, @textual_content)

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

  end
end
