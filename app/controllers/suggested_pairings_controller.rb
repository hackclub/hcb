# frozen_string_literal: true

class SuggestedPairingsController < ApplicationController
  def ignore
    @pairing = SuggestedPairing.find(params[:id])
    authorize! @pairing

    @pairing.mark_ignored!
    ReceiptService::MatchLog.record!(receipt: @pairing.receipt, kind: "suggestion_ignored", ledger_item: @pairing.ledger_item, user: current_user)

    respond_to do |format|
      format.turbo_stream { render turbo_stream: generate_streams }
      format.html         {
        flash[:success] = "Suggestion ignored"
        redirect_back fallback_location: my_inbox_path
      }
    end
  end

  def accept
    @pairing = SuggestedPairing.find(params[:id])
    authorize! @pairing

    receipt = Receipt.transaction do
      fresh_receipt = Receipt.in_receipt_bin.lock.find_by(id: @pairing.receipt_id)
      next unless fresh_receipt && @pairing.reload.unreviewed?

      ledger_item = Ledger::Item.missing_receipt.lock("FOR NO KEY UPDATE").find_by(id: @pairing.ledger_item_id)
      next unless ledger_item

      @pairing.receipt = fresh_receipt
      @pairing.ledger_item = ledger_item
      @pairing.mark_accepted!
      fresh_receipt
    end

    unless receipt
      return respond_to do |format|
        format.turbo_stream { render turbo_stream: generate_streams }
        format.html {
          flash[:error] = "This receipt suggestion is no longer available."
          redirect_back fallback_location: my_inbox_path
        }
      end
    end

    @receiptable = @pairing.ledger_item
    @receipt = receipt
    ReceiptService::MatchLog.record!(receipt: @receipt, kind: "suggestion_accepted", ledger_item: @receiptable, user: current_user)

    if params[:memo] == "true"
      custom_memo = @receipt.suggested_memo
      @receiptable.update_custom_memo!(custom_memo)
      ReceiptService::MatchLog.record!(receipt: @receipt, kind: "memo_accepted", ledger_item: @receiptable, user: current_user)
    elsif @receipt.suggested_memo.present?
      ReceiptService::MatchLog.record!(receipt: @receipt, kind: "memo_declined", ledger_item: @receiptable, user: current_user)
    end

    respond_to do |format|
      format.turbo_stream { render turbo_stream: generate_streams }
      format.html         {
        flash[:success] = { text: "Receipt linked!", link: ledger_item_path(@receiptable), link_text: "View" }
        redirect_back fallback_location: my_inbox_path
      }
    end
  end

  def generate_streams
    streams = []

    pairings = current_user.receipt_bin.suggested_receipt_pairings

    current_slide = [pairings.size - 1, Integer(params[:current_slide] || 0)].min

    streams.append(
      turbo_stream.replace(
        "suggested_pairings",
        partial: "static_pages/suggested_pairings",
        locals: { pairings:, current_slide: }
      )
    )

    # The item's ledger row, if it's on the page: its receipt count and its
    # receipt buttons (see ledger/items/_receipt_action), like
    # ReceiptsController does after an upload.
    if @receiptable
      @receiptable.reload
      streams.append(turbo_stream.replace_all(".#{helpers.dom_id(@receiptable, :badges)}", partial: "ledger/items/badges", locals: { item: @receiptable }))
      streams.append(turbo_stream.replace([@receiptable, :receipt_action], partial: "ledger/items/receipt_action", locals: { item: @receiptable, updated: true }))
    end

    if @receipt
      streams.append(turbo_stream.remove("receipt_#{@receipt.id}"))
      streams.append(turbo_stream.refresh_link_modals)
      streams.append(turbo_stream.toggle_receipt_bin_pickers(visible: Receipt.in_receipt_bin.exists?(user: current_user)))
    end

    streams
  end

end
