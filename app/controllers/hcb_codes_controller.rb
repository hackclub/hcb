# frozen_string_literal: true

class HcbCodesController < ApplicationController
  include TagsHelper

  skip_before_action :signed_in_user, only: [:attach_receipt, :receipt_status, :receipt_link, :show]
  skip_verify_authorized only: [:receipt_status, :receipt_link]

  def show
    @hcb_code = HcbCode.find_by(hcb_code: params[:id]) || HcbCode.find(params[:id])
    authorize! @hcb_code
    @event =
      begin
        # Attempt to retrieve the event using the context of the
        # previous page. Has a high chance of erroring, but we'll give it
        # a shot.
        route = Rails.application.routes.recognize_path(request.referrer)
        model = route[:controller].classify.constantize
        object = model.find(route[:id])
        event = model == Event ? object : object.event
        raise StandardError unless @hcb_code.events.include?(event) && current_user.events.include?(event)

        event
      rescue
        @hcb_code.events.min_by do |e|
          e.users.include?(current_user) ? 0 : 1
        end
      rescue
        @hcb_code.event
      end

    hcb = @hcb_code.hcb_code
    hcb_id = @hcb_code.hashid

    return not_found if @hcb_code.unused?

    if params[:show_details] == "true" && @hcb_code.ach_transfer?
      ahoy.track "ACH details shown", hcb_code_id: @hcb_code.id
      @show_ach_details = true
    end

    @reverse_receipt_id = params[:reverse]

    if params[:frame]
      @frame = true
      @transaction_show_receipt_button = params[:transaction_show_receipt_button].nil? ? false : params[:transaction_show_receipt_button]
      @transaction_show_author_img = params[:transaction_show_author_img].nil? ? false : params[:transaction_show_author_img]
      @ledger_instance = params[:ledger_instance]

      render :show, layout: false
    else
      @frame = false
      render :show
    end
  rescue Authz::NotAuthorized => e
    if @hcb_code.stripe_card&.card_grant.present? && current_user == @hcb_code.stripe_card.card_grant.user
      redirect_to card_grant_path(@hcb_code.stripe_card.card_grant, frame: params[:frame])
    elsif @hcb_code.outgoing_disbursement?
      incoming_hcb_code = @hcb_code.outgoing_disbursement.disbursement.incoming_disbursement.local_hcb_code
      if signed_in? && allowed_to?(:show?, incoming_hcb_code)
        redirect_to hcb_code_path(incoming_hcb_code.hashid)
      else
        raise
      end
    else
      raise unless @event.is_public? && !params[:redirect_to_sign_in]

      if @hcb_code.canonical_transactions.any?
        txs = TransactionGroupingEngine::Transaction::All.new(event_id: @event.id).run
        pos = txs.index { |tx| tx.hcb_code == hcb } + 1
        page = (pos.to_f / EventsController::TRANSACTIONS_PER_PAGE).ceil

        redirect_to event_path(@event, page:, anchor: hcb_id)
      else
        redirect_to event_path(@event, anchor: hcb_id)
      end
    end
  end

  def edit
    @hcb_code = HcbCode.find_by(hcb_code: params[:id]) || HcbCode.find(params[:id])
    @event = @hcb_code.event
    @ai_memo = params[:display_ai_memo] == "true" ? @hcb_code.suggested_memos.last : nil

    authorize! @hcb_code

    if params[:inline].present?
      return render partial: "hcb_codes/memo/memo", locals: { hcb_code: @hcb_code, form: true, prepended_to_memo: params[:prepended_to_memo], location: params[:location], ledger_instance: params[:ledger_instance] }
    end

    @frame = turbo_frame_request?
    # On a transaction shared by several orgs, @event might not be the viewer's.
    # Then only suggest memos from this transaction's own receipts, not from the
    # org's other transactions.
    @suggested_memos = if @event && allowed_to?(:view_memo_suggestions?, @event)
                         ::HcbCodeService::SuggestedMemos.new(hcb_code: @hcb_code, event: @event).run
                       else
                         @hcb_code.suggested_memos
                       end.first(4)
  end

  def update
    @hcb_code = HcbCode.find_by(hcb_code: params[:id]) || HcbCode.find(params[:id])

    authorize! @hcb_code
    hcb_code_params = params.require(:hcb_code).permit(:memo, :prepended_to_memo, :location, :ledger_instance)
    hcb_code_params[:memo] = hcb_code_params[:memo].presence

    previous_memo = @hcb_code.ledger_item&.custom_memo
    displayed_memo = @hcb_code.memo # what the rename form was filled with
    @hcb_code.update_custom_memo!(hcb_code_params[:memo])
    if params[:hcb_code][:saw_suggestion] == "true"
      ReceiptService::MatchLog.record_memo!(ledger_item: @hcb_code.ledger_item, previous_memo:, displayed_memo:, memo: hcb_code_params[:memo], user: current_user)
    end

    if params[:hcb_code][:inline].present?
      return render partial: "hcb_codes/memo/memo", locals: { hcb_code: @hcb_code, form: false, prepended_to_memo: params[:hcb_code][:prepended_to_memo], location: params[:hcb_code][:location], ledger_instance: params[:hcb_code][:ledger_instance], renamed: true }
    end

    if @hcb_code.card_grant?
      @card_grant = @hcb_code.card_grant
      @event = @card_grant.event
      return render partial: "card_grants/details", locals: { card_grant: @card_grant }
    else
      redirect_to @hcb_code
    end
  end

  def attach_receipt
    @hcb_code = HcbCode.find(params[:id])
    @event = @hcb_code.event
    @secret = params[:s]

    authorize! @hcb_code

  rescue Authz::NotAuthorized
    raise unless HcbCode.find_signed(@secret, purpose: :receipt_upload) == @hcb_code
  end

  def receipt_link
    hcb_code = HcbCode.find(params[:id])
    expiry = HcbCodeHelper.receipt_link_expires_at(hcb_code, params[:token])

    raise ActionController::RoutingError.new("Not Found") if expiry.nil?

    signed_id_ttl = [expiry - Time.current, 2.weeks].min.clamp(1.second, 2.weeks)

    redirect_to attach_receipt_hcb_code_path(
      id: hcb_code.hashid,
      s: hcb_code.signed_id(expires_in: signed_id_ttl, purpose: :receipt_upload)
    )
  rescue ActiveRecord::RecordNotFound
    raise ActionController::RoutingError.new("Not Found")
  end

  def send_receipt_sms
    @hcb_code = HcbCode.find(params[:id])

    authorize! @hcb_code

    cpt = @hcb_code.canonical_pending_transactions.first

    if cpt
      CanonicalPendingTransaction::SendTwilioReceiptMessageJob.perform_now(cpt_id: cpt.id, user_id: current_user.id)
      flash[:success] = "SMS queued for delivery!"
    else
      flash[:error] = "This transaction doesn't support SMS notifications."
    end

    redirect_back fallback_location: @hcb_code
  end

  def dispute
    @hcb_code = HcbCode.find(params[:id])

    authorize! @hcb_code

    can_dispute, error_reason = ::HcbCodeService::CanDispute.new(hcb_code: @hcb_code).run

    if can_dispute
      redirect_to helpers.disputed_transactions_airtable_form_url(hcb_code: @hcb_code, user: current_user), allow_other_host: true
    else
      redirect_to @hcb_code, flash: { error: error_reason }
    end
  end

  def receipt_status
    @secret = params[:s]
    @hcb_code = HcbCode.find_signed(@secret, purpose: :receipt_status)

    if @hcb_code.nil?
      raise Authz::Forbidden
    end

    file_name = @hcb_code.ledger_item&.missing_receipt? ? "receipt_status_upload.png" : "receipt_status_uploaded.png"

    send_file Rails.root.join("app", "assets", "images", file_name), type: "image/png", disposition: "inline"
  end

end
