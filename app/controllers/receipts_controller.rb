# frozen_string_literal: true

class ReceiptsController < ApplicationController
  skip_verify_authorized only: :create
  skip_before_action :signed_in_user, only: :create
  before_action :set_paper_trail_whodunnit, only: :create
  before_action :find_receiptable, only: [:create, :link, :link_modal]
  before_action :set_event, only: [:create, :link]
  before_action :set_transaction_display_data
  before_action :set_receipt, only: [:destroy, :reverse]

  def destroy
    @receiptable = @receipt.receiptable
    @hcb_code = @receipt.hcb_code
    authorize! @receipt

    success = @receipt.destroy
    ReceiptService::MatchLog.record!(receipt: @receipt, kind: "receipt_deleted", user: current_user) if success && @receiptable.nil?

    respond_to do |format|
      format.turbo_stream { render turbo_stream: generate_streams }
      format.html         {
        if params[:popover]&.starts_with?("HcbCode:")
          flash[:popover] = params[:popover].gsub("HcbCode:", "")
        end

        if success
          flash[:success] = "Deleted receipt"
          redirect_back fallback_location: @receiptable || my_inbox_path
        else
          flash[:error] = "Failed to delete receipt"
          redirect_back fallback_location: @receiptable || my_inbox_path
        end
      }
    end
  end

  def link
    params.require(:receipt_id)
    params.require(:receiptable_type)
    params.require(:receiptable_id)

    @receipt = Receipt.find(params[:receipt_id])

    authorize! @receipt
    authorize! @receiptable, with: ReceiptablePolicy

    @receipt.update!(receiptable: @receiptable)
    ReceiptService::MatchLog.record!(receipt: @receipt, kind: "manually_linked", ledger_item: @receiptable, user: current_user) if @receiptable.is_a?(Ledger::Item)

    respond_to do |format|
      format.turbo_stream { render turbo_stream: generate_streams }
      format.html         {
        if params[:show_link]
          flash[:success] = { text: "Receipt linked!", link: (hcb_code_path(@hcb_code) if @hcb_code), link_text: "View" }
        else
          flash[:success] = "Receipt added!"
        end

        if params[:popover]&.starts_with?("HcbCode:")
          flash[:popover] = params[:popover].gsub("HcbCode:", "")
        end

        if (safe_redirect = url_from(params[:redirect_url]))
          redirect_to safe_redirect
        else
          redirect_back fallback_location: @hcb_code || @receiptable
        end
      }
    end
  end

  def reimbursement_form
    @receipt = current_user.receipts.in_receipt_bin.find(params[:id])
    authorize! @receipt, to: :link?
  end

  def link_modal
    authorize! @receiptable, with: ReceiptablePolicy

    @receipts = Receipt.in_receipt_bin.with_attached_file.preload(:user, :suggested_pairings).where(user: current_user).order(created_at: :desc)
    @show_link = params[:show_link]
    @streams = defined?(params[:streams]) ? params[:streams] : true
    @suggested_receipt_ids = []

    if params[:popover].present?
      @popover = params[:popover]
    end

    # Receipts the suggester already matched with this transaction come first.
    if @receiptable.is_a?(Ledger::Item)
      pairings_sql = <<~SQL
        LEFT JOIN (#{@receiptable.suggested_pairings.to_sql}) sp
        ON sp.receipt_id = receipts.id
      SQL
      @receipts = @receipts.joins(pairings_sql).reorder("sp.distance ASC, receipts.created_at DESC")
      @suggested_receipt_ids = @receipts.limit(3).where("sp.distance <= ?", 1000).pluck(:id)
    end

    render :link_modal, layout: false

  end

  def create
    streams = []

    file_param = params[:ledger_instance].present? ? "file_#{params[:ledger_instance]}" : "file"
    params.require(file_param)
    params.require(:upload_method)

    begin
      if @receiptable
        authorize! @receiptable, to: :upload?, with: ReceiptablePolicy
      end
    rescue Authz::NotAuthorized
      raise unless @hcb_code && HcbCode.find_signed(params[:s], purpose: :receipt_upload) == @hcb_code

      # The signed link lets someone add a receipt, not see the transaction or
      # the receipts already on it, so they only get what's on the link's page.
      link_only = true
    end
    authorized = true

    return unless params[file_param].present?

    streams = []
    @frame ||= %w[transaction_popover transaction_popover_drag_and_drop].include?(params[:upload_method])

    params[file_param].map do |file|
      (receipt, ) = ::ReceiptService::Create.new(
        receiptable: @receiptable,
        uploader: current_user,
        attachments: [file],
        upload_method: params[:upload_method]
      ).run!
      next if link_only
      next if @frame && (@hcb_code || @receiptable.is_a?(Ledger::Item)) # The popover's whole list is replaced below.
      next if @receiptable && !on_page_of_receipt_hcb_code? && !on_ledger_item_page?

      streams.append(turbo_stream.prepend(
                       @ledger_instance.present? ? "#{@ledger_instance}_receipts_list" : "receipts_list",
                       partial: "receipts/receipt",
                       locals: { receipt:, show_delete_button: true, show_reimbursements_button: true, show_receipt_bin_button: true, link_to_file: true, turbo_for_deletion: true }
                     ))
    end

    streams += generate_streams unless link_only

    if link_only
      flash.now[:success] = "#{"Receipt".pluralize(params[file_param].length)} added!"
      streams.append(turbo_stream.replace("flash-container", partial: "application/flash"))
      streams.append(link_upload_form_stream)
    elsif replace_upload_form?
      # The new receipt shows up as its own card, so the form just resets
      streams.append(upload_form_stream)
    end

    flash_type = :success
    if params[:show_link]
      flash_message = { text: "#{"Receipt".pluralize(params[file_param].length)} added!", link: (hcb_code_path(@hcb_code) if @hcb_code), link_text: "View" }
    else
      flash_message = "#{"Receipt".pluralize(params[file_param].length)} added!"
    end

  rescue => e
    Rails.error.report(e) unless e.is_a?(ActiveRecord::RecordInvalid)

    flash_type = :error
    flash_message = "There was an error uploading your receipt. Please try again."

    if @receiptable
      flash.now[:error] = flash_message
      streams.append(turbo_stream.replace("flash-container", partial: "application/flash"))
      # Re-render the form too, or it stays stuck on "Uploading...". Only for
      # someone allowed to upload: both say things about the receiptable (its
      # receipts, whether one is missing) that a refused request shouldn't learn.
      if !authorized
        # Just the flash
      elsif link_only
        streams.append(link_upload_form_stream(error: "Upload failed. Try again."))
      elsif @receiptable.is_a?(Reimbursement::Expense)
        # An expense's form is part of its receipts frame (see reimbursement/expenses/_receipts)
        streams.append(turbo_stream.replace("receipts_for_#{@receiptable.id}", partial: "reimbursement/expenses/receipts", locals: { expense: @receiptable, error: "Upload failed. Try again." }))
      elsif replace_upload_form? && params[:upload_method].present?
        # Without an upload_method, the request didn't come from this form, and
        # a re-rendered one would send the blank value back and fail again
        streams.append(upload_form_stream(error: "Upload failed. Try again."))
      end
    else
      streams.append(
        turbo_stream.replace(
          :receipt_upload_form,
          partial: "receipts/form_v3", locals: {
            upload_method: "receipt_center",
            restricted_dropzone: true,
            error: e.message
          }
        )
      )
    end
  ensure
    respond_to do |format|
      format.turbo_stream { render turbo_stream: streams, status: (flash_type == :error ? :unprocessable_content : :ok) }
      format.html         {
        flash[flash_type] = flash_message if flash_message && flash_type
        if (safe_redirect = url_from(params[:redirect_url]))
          redirect_to safe_redirect
        elsif link_only
          redirect_to attach_receipt_hcb_code_path(@hcb_code, s: params[:s])
        elsif @hcb_code&.stripe_card&.card_grant.present?
          redirect_to @hcb_code.stripe_card.card_grant
        else
          if params[:popover]&.starts_with?("HcbCode:")
            flash[:popover] = params[:popover].gsub("HcbCode:", "")
          end

          redirect_back fallback_location: URI.parse(@receiptable&.try(:url) || url_for(@receiptable) || my_inbox_path)
        end
      }
    end
  end

  def reverse
    authorize! @receipt
    @receiptable = @receipt.receiptable
    @hcb_code = @receipt.hcb_code

    if @receipt.suggested_pairings.accepted.any?
      pairing = @receipt.suggested_pairings.accepted.first
      success = pairing.mark_reversed!
    else
      success = @receipt.update(receiptable: nil)
    end
    if success && @receiptable.present?
      ReceiptService::MatchLog.record!(receipt: @receipt, kind: "reversed", ledger_item: (@receiptable if @receiptable.is_a?(Ledger::Item)), user: current_user)
    end
    Receipt::SuggestPairingsJob.perform_later(@receipt, resuggestion: true) if success && @receiptable.present?

    respond_to do |format|
      format.turbo_stream { render turbo_stream: generate_streams }
      format.html         {
        if params[:popover]&.starts_with?("HcbCode:")
          flash[:popover] = params[:popover].gsub("HcbCode:", "")
        end

        if success
          flash[:success] = {
            text: "Moved receipt to your",
            link: my_inbox_path,
            link_text: "receipt bin"
          }
          redirect_back fallback_location: @receiptable || my_inbox_path
        else
          flash[:error] = "Failed to move receipt to your receipt bin"
          redirect_back fallback_location: @receiptable || my_inbox_path
        end
      }
    end
  end

  private

  # The receipts page reloads its own form, and an expense's form comes back
  # with its receipts frame (see generate_streams); everywhere else, create
  # re-renders it
  def replace_upload_form?
    return false if @receiptable.is_a?(Reimbursement::Expense)

    !(@receiptable && %w[receipts_page receipts_page_drag_and_drop].include?(params[:upload_method]))
  end

  # The upload form, re-rendered after an upload: reset, or with an `error:`
  def upload_form_stream(**status)
    upload_method = params[:upload_method].to_s.delete_suffix("_drag_and_drop")
    config = {
      upload_method:,
      restricted_dropzone: upload_method != "transaction_page",
      include_spacing: upload_method != "receipt_center",
      global_paste: !@receiptable,
      turbo: true,
      **status
    }
    if @receiptable
      config[:enable_linking] = true
      config[:receiptable] = @receiptable
    end
    if @frame && (@hcb_code || @receiptable.is_a?(Ledger::Item))
      config[:restricted_dropzone] = true
      config[:upload_method] = "transaction_popover"
      config[:popover] = "HcbCode:#{@hcb_code.hashid}" if @hcb_code
      config[:show_receipt_button] = @show_receipt_button
      config[:show_author_img] = @show_author_img
    end
    turbo_stream.replace(@receiptable ? "#{@receiptable.id}_receipt_upload_form" : :receipt_upload_form, partial: "receipts/form_v3", locals: config)
  end

  # The form on the signed link's page (hcb_codes/attach_receipt), re-rendered
  # with the same details that page already shows
  def link_upload_form_stream(**status)
    turbo_stream.replace(
      "#{@receiptable.id}_receipt_upload_form",
      partial: "receipts/form_v3",
      locals: {
        receiptable: @receiptable.reload,
        upload_method: "attach_receipt_page",
        include_spacing: true,
        show_banner: true,
        secret: params[:s],
        global_paste: true,
        turbo: true,
        **status
      }
    )
  end

  # A transaction's receipts are attached to its ledger item, never its HCB code
  # (https://github.com/hackclub/hcb/issues/14106).
  RECEIPTABLE_TYPE_MAP = [CanonicalTransaction, Transaction, StripeAuthorization,
                          EmburseTransaction, Reimbursement::Expense, Reimbursement::Expense::Mileage,
                          Reimbursement::Expense::Fee, Ledger::Item, Payment,
                          Payroll::Invoice].index_by(&:to_s).freeze

  def find_receiptable
    return unless params[:receiptable_type].present?
    return unless params[:receiptable_id].present?
    return unless RECEIPTABLE_TYPE_MAP[params[:receiptable_type]]

    @klass = RECEIPTABLE_TYPE_MAP[params[:receiptable_type]]
    @receiptable = @klass.find(params[:receiptable_id])
    # The transaction's HCB code, whether the receipt is being attached to the
    # code itself or to its ledger item. Nil for every other receiptable.
    @hcb_code = @receiptable.try(:receipt_hcb_code)
  end

  def generate_streams
    streams = []

    # Take the receipt's old card out of whatever list showed it (the Receipt
    # Bin, a picker) before the lists below are re-rendered: a card in those
    # has the same `receipt_<id>` DOM id, so a remove streamed after the
    # re-render would delete the card just linked to an expense or ledger item.
    if @receipt && on_page_of_receipt_hcb_code?
      streams.append(turbo_stream.append(
                       :receipts_list,
                       partial: "receipts/receipt",
                       locals: { receipt: @receipt, show_delete_button: true, show_receipt_bin_button: true, link_to_file: true }
                     ))
    elsif @receipt
      streams.append(turbo_stream.remove("receipt_#{@receipt.id}"))
    end

    if @receipt
      if @frame
        streams.append(turbo_stream.remove("modal_receipt_#{@receipt.id}"))
      else
        streams.append(turbo_stream.remove("receipt_#{@receipt.id}"))
      end
    end

    if current_user
      streams.append(
        turbo_stream.replace(
          "suggested_pairings",
          partial: "static_pages/suggested_pairings",
          locals: { pairings: current_user.receipt_bin.suggested_receipt_pairings, current_slide: 0 }
        )
      )
      streams.append(
        turbo_stream.replace(
          "receipts_blankslate",
          partial: "receipts/blankslate", locals: {
            count: Receipt.in_receipt_bin.where(user: current_user).count
          }
        )
      )
    end

    if @hcb_code
      if @hcb_code.canonical_transactions&.any?
        @hcb_code.canonical_transactions.each do |ct|
          streams.append(turbo_stream.remove("transaction_details_#{ct.__id__}"))
          streams.append(turbo_stream.replace(
                           ct.local_hcb_code.hashid,
                           partial: "canonical_transactions/canonical_transaction",
                           locals: @frame && @event ? { ct:, event: @event, show_amount: true, updated_via_turbo_stream: true, show_author_column: @show_author_img, receipt_upload_button: @show_receipt_button, show_tags: on_hcb_code_page? } : { ct:, event: @hcb_code.event, force_display_details: true, show_author_column: @show_author_img, receipt_upload_button: @show_receipt_button, show_event_name: @show_event_name, updated_via_turbo_stream: true, show_tags: on_hcb_code_page? }
                         ))
        end
      else
        @hcb_code.canonical_pending_transactions&.each do |pt|
          streams.append(turbo_stream.remove("transaction_details_#{pt.__id__}"))
          streams.append(turbo_stream.replace(
                           pt.local_hcb_code.hashid,
                           partial: "canonical_pending_transactions/canonical_pending_transaction",
                           locals: @frame && @event ? { pt:, event: @event, show_amount: true, updated_via_turbo_stream: true, show_author_column: @show_author_img, receipt_upload_button: @show_receipt_button, show_tags: on_hcb_code_page? } : { pt:, event: @hcb_code.event, force_display_details: true, show_author_column: @show_author_img, receipt_upload_button: @show_receipt_button, show_event_name: @show_event_name, updated_via_turbo_stream: true, show_tags: on_hcb_code_page? }
                         ))
        end
      end
    end

    if @receiptable.is_a?(Reimbursement::Expense)
      streams.append(
        turbo_stream.replace(
          "receipts_for_#{@receiptable.id}",
          partial: "reimbursement/expenses/receipts", locals: {
            expense: @receiptable
          }
        )
      )
      streams.append(
        turbo_stream.replace(
          "action-wrapper",
          partial: "reimbursement/reports/actions",
          locals: { report: @receiptable.report, user: @receiptable.report.user }
        )
      )
    end

    if @hcb_code && (@frame || on_page_of_receipt_hcb_code?)
      # TODO: remove this stream, and `hcb_codes/_stripe_card_receipts`, once
      # the ledger item show page has replaced the HCB code transaction page.
      # The ledger equivalent is streamed below.
      unless @hcb_code.stripe_refund?
        banner_id = @frame ? helpers.dom_id(@hcb_code, :popover_stripe_card_receipts) : "#{@ledger_instance}_stripe_card_receipts"
        streams.append(
          turbo_stream.replace(
            banner_id,
            partial: "hcb_codes/stripe_card_receipts",
            locals: { banner_id: }
          )
        )
      end

      list_id = @frame ? helpers.dom_id(@hcb_code, :popover_receipts_list) : "#{@ledger_instance}_receipts_list"
      streams.append(
        turbo_stream.replace(
          list_id,
          partial: "receipts/list_v2",
          locals: { list_id:, receipts: @hcb_code.receipts, popover: (@frame ? "HcbCode:#{@hcb_code.hashid}" : nil), transaction_show_receipt_button: @show_receipt_button, transaction_show_author_img: @show_author_img }
        )
      )
    end

    # The ledger item show page renders its own copy of the receipt banner, keyed
    # by the ledger item's hashid instead of by `@ledger_instance`.
    ledger_item = @receiptable.is_a?(Ledger::Item) ? @receiptable : @receiptable.try(:ledger_item)

    # Swap the receipt buttons on the item's ledger row (see
    # ledger/items/_receipt_action) for "Uploaded!" once it has a receipt. Rows
    # without the buttons have no element with this id, so it's a no-op there.
    if ledger_item&.hcb_code.present?
      streams.append(
        turbo_stream.replace(
          [ledger_item, :receipt_action],
          partial: "ledger/items/receipt_action",
          locals: { item: ledger_item.reload, updated: true }
        )
      )

      # Destroying or reversing one of several receipts leaves the count positive too
      added = action_name.in?(%w[create link]) && ledger_item.receipt_count.positive?

      if @frame
        # A popover gets its flash from frame responses (see ui.js), which this
        # isn't, so stream it in
        if added
          streams.append(turbo_stream.update("shared_popover_flash", partial: "application/flash_messages", locals: { messages: { "success" => "Receipt added!" } }))
        end
      elsif on_inbox_page?
        # The inbox only lists charges missing a receipt, so reload it rather than
        # leave the row (and the counts above it) looking like nothing happened
        flash[:success] = "Receipt added!" if added
        streams.append(turbo_stream.refresh(request_id: nil))
      end
    end

    # The ledger item show page lists the item's own receipts (see
    # ledger/items/show), so refresh the list from the item, code or no code.
    if ledger_item.present? && (@frame || on_ledger_item_page?)
      streams.append(
        turbo_stream.replace(
          "#{ledger_item.hashid}_stripe_card_receipts",
          partial: "ledger/items/stripe_card_receipts",
          locals: { ledger_item: }
        )
      )

      # Both popovers key their list by the HCB code when there is one, and the
      # block above already streamed it.
      unless @frame && @hcb_code
        list_id = @frame ? helpers.dom_id(ledger_item, :popover_receipts_list) : "#{@ledger_instance}_receipts_list"
        streams.append(
          turbo_stream.replace(
            list_id,
            partial: "receipts/list_v2",
            locals: { list_id:, receipts: ledger_item.receipts, popover: nil, transaction_show_receipt_button: @show_receipt_button, transaction_show_author_img: @show_author_img }
          )
        )
      end
    end

    # Update the receipt count on the item's ledger row, if it's on the page
    if ledger_item.present?
      streams.append(turbo_stream.replace([ledger_item, :badges], partial: "ledger/items/badges", locals: { item: ledger_item }))
    end

    unless params[:upload_method].to_s.delete_suffix("_drag_and_drop") == "transaction_page"
      streams.append(turbo_stream.refresh_link_modals)
    end

    streams
  end

  def set_event
    route = Rails.application.routes.recognize_path(request.referrer)
    return unless route[:controller].classify == "Event"

    @event = Event.friendly.find(route[:id]) rescue nil
  end

  def set_receipt
    @receipt = Receipt.find(params[:id])
  end

  def on_hcb_code_page?
    route = Rails.application.routes.recognize_path(request.referrer)
    return route[:controller].classify == "HcbCode"
  end

  # On the HCB code page of the transaction the receipt is for, rather than one
  # that lists it among a subscription's other charges. Only the former shows
  # this transaction's receipt list, so only it gets the streams updating it.
  #
  # TODO: `on_ledger_item_page?` needs the same check once the ledger item page
  # lists a subscription's transactions.
  def on_page_of_receipt_hcb_code?
    return false unless on_hcb_code_page?
    # A popover is always about its own transaction, whatever page it's open on.
    # Receiptables with no HCB code behave as they did before this check.
    return true if @frame || @hcb_code.nil?

    route = Rails.application.routes.recognize_path(request.referrer)
    route[:id].in?([@hcb_code.hashid, @hcb_code.hcb_code])
  end

  def on_ledger_item_page?
    route = Rails.application.routes.recognize_path(request.referrer)
    return route[:controller].classify == "Ledger::Item"
  end

  def on_inbox_page?
    route = Rails.application.routes.recognize_path(request.referrer)
    route[:controller] == "my" && route[:action] == "inbox"
  end

  def set_transaction_display_data
    @frame = params[:popover].present?
    @show_receipt_button = params[:show_receipt_button] == "true"
    @show_author_img = params[:show_author_img] == "true"
    @show_event_name = params[:show_event_name] == "true"
    @ledger_instance = params[:ledger_instance]
  end

end
