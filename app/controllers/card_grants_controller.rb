# frozen_string_literal: true

class CardGrantsController < ApplicationController
  include SetEvent
  include SetLedgerFilters

  skip_before_action :signed_in_user, only: [:index, :card_index, :transaction_index, :show, :spending]
  skip_verify_authorized only: [:show, :spending]

  before_action :set_event, only: [:new, :create, :index, :card_index, :transaction_index, :bulk_upload_form, :bulk_upload, :bulk_upload_template]
  before_action :set_card_grant, except: [:new, :create, :index, :card_index, :transaction_index, :bulk_upload_form, :bulk_upload, :bulk_upload_template]

  def index
    authorize! @event, to: :card_grant_overview?
  end

  def card_index
    authorize! @event, to: :card_grant_overview?

    unless turbo_frame_request?
      redirect_to event_card_grant_overview_path(@event, request.query_parameters)
      return
    end

    # The search query name was historically `search`. It has since been renamed
    # to `q`. This following line retains backwards compatibility.
    params[:q] ||= params[:search]

    card_grants_page = (params[:page] || 1).to_i
    card_grants_per_page = safe_per(20)

    status_options = CardGrant::FILTERABLE_STATES.map { |state, label| [label, state] }
    @filter_options = [
      { key: "status", label: "Status", type: "select", options: status_options }
    ]
    @has_filter = CardGrant::FILTERABLE_STATES.key?(params[:status])

    @card_grants = @event.card_grants.includes(:disbursement, :user, :stripe_card, :pre_authorization, :subledger, :ledger, :reimbursement_report).order(created_at: :desc)
    if params[:q].present?
      @card_grants = if organizer_signed_in?
                       @card_grants.search(params[:q])
                     else
                       @card_grants.public_search(params[:q])
                     end
    end
    @card_grants = @card_grants.filter_by_state(params[:status])
    @paginated_card_grants = @card_grants.page(card_grants_page).per(card_grants_per_page)
  end

  def transaction_index
    authorize! @event, to: :card_grant_overview?

    @subledger = true

    @use_card_grant_ledgers = true
    set_ledger_filters
    return if performed?

    @per = safe_per(25)
    @ledger = @event.ledger
    @items = ledger_query.execute(ledgers: @ledgers).page(params[:page]).per(@per)
  end

  def new
    @card_grant = @event.card_grants.build(email: params[:email])

    authorize! @card_grant

    @event.create_card_grant_setting! unless @event.card_grant_setting.present?

    @card_grant.amount_cents = params[:amount_cents] if params[:amount_cents]
    @card_grant.purpose = params[:purpose].to_s.first(CardGrant::MAXIMUM_PURPOSE_LENGTH) if params[:purpose]
    @card_grant.instructions = params[:instructions] if params[:instructions]
  end

  def create
    params[:card_grant][:amount_cents] = Monetize.parse(params[:card_grant][:amount_cents]).cents
    @card_grant = @event.card_grants.build(params.require(:card_grant).permit(:email, :amount_cents, :expiration_at, :purpose, :one_time_use, :pre_authorization_required, :invite_message, :instructions).merge(sent_by: current_user))

    authorize! @card_grant

    begin
      # There's no way to save a card grant without potentially triggering an
      # exception as under the hood it calls `DisbursementService::Create` and a
      # number of other methods (e.g. `save!`) which either succeed or raise.
      @card_grant.save!
    rescue => e
      case e
      when ActiveRecord::RecordInvalid
        # We expect to encounter validation errors from `CardGrant`, but anything
        # else is the result of downstream logic which shouldn't fail.
        raise e unless e.record.is_a?(CardGrant)

        flash[:error] = @card_grant.errors.full_messages.to_sentence
      when DisbursementService::Create::UserError
        flash[:error] = e.message
      else
        raise e
      end

      render(:new, status: :unprocessable_content)
      return
    end

    flash[:success] = "Grant sent to #{@card_grant.email}!"
    redirect_back_or_to event_transfers_path(@event)
  end

  def bulk_upload_form
    authorize! @event, to: :bulk_upload_card_grants?
  end

  def bulk_upload
    authorize! @event, to: :bulk_upload_card_grants?

    unless params[:csv_file].present?
      flash[:error] = "Please select a CSV file to upload"
      render :bulk_upload_form, status: :unprocessable_content
      return
    end

    result = CardGrantService::BulkCreate.new(
      event: @event,
      csv_file: params[:csv_file],
      sent_by: current_user
    ).run

    if result.success?
      flash[:success] = "#{result.card_grants.count} grants sent!"
      redirect_to event_card_grant_overview_path(@event)
    else
      flash.now[:error] = result.errors.join(". ")
      render :bulk_upload_form, status: :unprocessable_content
    end
  rescue DisbursementService::Create::UserError => e
    flash.now[:error] = e.message
    render :bulk_upload_form, status: :unprocessable_content
  end

  def bulk_upload_template
    authorize! @event, to: :bulk_upload_card_grants?

    csv_content = CSV.generate do |csv|
      csv << %w[email amount_cents purpose instructions one_time_use pre_authorization_required invite_message merchant_lock category_lock keyword_lock banned_merchants banned_categories]
      csv << ["recipient@example.com", "1000", "Pizza for club meeting", "Please only purchase pizza for the meeting.", "false", "false", "Thanks for your help!", "", "", "", "", ""]
    end

    send_data csv_content,
              filename: "card_grants_template.csv",
              type: "text/csv",
              disposition: "attachment"
  end

  def edit_purpose
    authorize! @card_grant
  end

  def edit_actions
    authorize! @card_grant
  end

  def edit_balance
    authorize! @card_grant
  end

  def edit_usage_restrictions
    authorize! @card_grant
  end

  def edit_expiration
    authorize! @card_grant
  end

  def edit_topup
    authorize! @card_grant
  end

  def edit_withdraw
    authorize! @card_grant
  end

  def permit_merchant
    authorize! @card_grant

    merchant_lock = @card_grant.merchant_lock
    if merchant_lock.include?(params[:merchant])
      flash[:error] = "Merchant is already permitted."
      redirect_back fallback_location: card_grant_path(@card_grant) and return
    end

    merchant_lock << params[:merchant]
    @card_grant.save!

    flash[:success] = "Merchant permitted."
    redirect_back fallback_location: card_grant_path(@card_grant)
  end


  def update
    authorize! @card_grant

    if @card_grant.update(params.require(:card_grant).permit(:purpose, :instructions, :merchant_lock, :category_lock, :keyword_lock, :expiration_at))
      flash[:success] = "Card grant updated."
    else
      flash[:error] = @card_grant.errors.full_messages.to_sentence
    end

    redirect_to card_grant_path(@card_grant)
  end

  def clear_purpose
    authorize! @card_grant, to: :update?
    @card_grant.update!(purpose: nil)
    flash[:success] = "Purpose cleared."
    redirect_to card_grant_path(@card_grant)
  end

  def show
    if !signed_in?
      url_queries = { return_to: card_grant_path(@card_grant) }
      url_queries[:email] = params[:email] if params[:email]
      return redirect_to auth_users_path(url_queries), flash: { info: "To continue, please sign in with the email you received the grant." }
    end

    authorize! @card_grant

    if @card_grant.pre_authorization&.unauthorized? && !organizer_signed_in?
      return redirect_to card_grant_pre_authorizations_path(@card_grant)
    end

    @event = @card_grant.event
    @card = @card_grant.stripe_card

    @per = safe_per(25)
    @ledger = @card_grant.ledger
    # Grantees aren't members of the event, so Ledger::ItemPolicy#show? checks
    # every card charge's cardholder (and HcbCodePolicy#user_made_purchase? its
    # pending transaction).
    @items = Ledger::Query.new({}).execute(ledgers: [@card_grant.ledger], preloads: [{ hcb_code: { canonical_pending_transactions: :raw_pending_stripe_transaction }, linked_object: { stripe_card: { stripe_cardholder: :user } } }]).page(params[:page]).per(@per)

    @show_card_details = params[:show_details] == "true"

    @frame = params[:frame].present?

    render :show, layout: !@frame

  rescue Authz::NotAuthorized
    redirect_to auth_users_path(return_to: card_grant_path(@card_grant), error: "unauthorised_card_grant")
  end

  def spending
    authorize! @card_grant

    @event = @card_grant.event
    @card = @card_grant.stripe_card

    @per = safe_per(25)
    @ledger = @card_grant.ledger
    # Grantees aren't members of the event, so Ledger::ItemPolicy#show? checks
    # every card charge's cardholder (and HcbCodePolicy#user_made_purchase? its
    # pending transaction).
    @items = Ledger::Query.new({}).execute(ledgers: [@card_grant.ledger], preloads: [{ hcb_code: { canonical_pending_transactions: :raw_pending_stripe_transaction }, linked_object: { stripe_card: { stripe_cardholder: :user } } }]).page(params[:page]).per(@per)

    @frame = params[:frame].present?

    if organizer_signed_in? && !@frame
      # If trying to view spending page outside a frame, redirect to the show page
      return redirect_to @card_grant
    end

    render :spending, layout: !@frame
  end

  def activate
    authorize! @card_grant

    unless params[:terms] == "1"
      return redirect_to @card_grant, flash: { error: "You must agree to the Card Issuing Terms to activate a virtual card." }
    end

    unless @card_grant.user.phone_number_verified_or_bypassed?
      settings_path = current_user == @card_grant.user ? my_settings_path : edit_user_path(@card_grant.user)
      return redirect_to @card_grant, flash: { error: { "text" => "Please verify your phone number before activating your grant card.", "link_text" => "Go to settings", "link" => settings_path } }
    end

    @card_grant.create_stripe_card(request.remote_ip)

    redirect_to @card_grant
  rescue Stripe::InvalidRequestError => e
    redirect_to @card_grant, flash: { error: "This card could not be activated: #{e.message}" }
  rescue Errors::StripeInvalidNameError => e
    redirect_to @card_grant, flash: { error: e.message }
  end

  def accept_as_reimbursement
    if @card_grant.reimbursement_report.present? && (@card_grant.user == current_user || current_user.admin?)
      authorize! @card_grant.reimbursement_report, to: :show?
      return redirect_to @card_grant.reimbursement_report, flash: { success: "Opened a reimbursement report for your grant." }
    end

    authorize! @card_grant

    report = @card_grant.with_lock do
      next @card_grant.reimbursement_report if @card_grant.reimbursement_report

      # Re-authorize on the locked, reloaded record so a concurrent activation can't be converted.
      authorize! @card_grant
      @card_grant.convert_to_reimbursement_report!(accepted_by: current_user)
    end

    redirect_to report, flash: { success: "Opened a reimbursement report for your grant." }
  rescue ArgumentError, DisbursementService::Create::UserError => e
    redirect_to @card_grant, flash: { error: "This grant could not be opened as a reimbursement: #{e.message}" }
  end

  def cancel
    authorize! @card_grant

    @card_grant.cancel!(current_user)

    redirect_back_or_to event_transfers_path(@card_grant.event), flash: { success: "Grant canceled." }
  end

  def topup
    authorize! @card_grant

    @card_grant.topup!(amount_cents: Monetize.parse(params[:amount]).cents, topped_up_by: current_user)

    redirect_to @card_grant, flash: { success: "Grant topped up." }
  rescue DisbursementService::Create::UserError => e
    redirect_to @card_grant, flash: { error: e.message }
  end

  def withdraw
    authorize! @card_grant

    @card_grant.withdraw!(amount_cents: Monetize.parse(params[:amount]).cents, withdrawn_by: current_user)

    redirect_to @card_grant, flash: { success: "Funds withdrawn from grant." }

  rescue => e
    Rails.error.report(e) unless e.is_a?(ArgumentError)

    redirect_to @card_grant, flash: { error: e.message }
  end

  def convert_to_reimbursement_report
    authorize! @card_grant

    report = @card_grant.convert_to_reimbursement_report!(accepted_by: current_user)

    redirect_to report, flash: { success: "Grant converted into a reimbursement report." }
  rescue ArgumentError, DisbursementService::Create::UserError => e
    redirect_to @card_grant, flash: { error: "This grant could not be converted into a reimbursement report: #{e.message}" }
  end

  def toggle_one_time_use
    authorize! @card_grant

    @card_grant.update(one_time_use: !@card_grant.one_time_use)

    redirect_to @card_grant, flash: { success: "#{@card_grant.one_time_use ? "Enabled" : "Disabled"} one time use for this card grant." }
  end

  def disable_pre_authorization
    authorize! @card_grant

    @card_grant.pre_authorization&.destroy!
    @card_grant.update(pre_authorization_required: false)

    redirect_to @card_grant, flash: { success: "Pre-authorization disabled for this card grant." }
  end

  private

  def set_card_grant
    @card_grant = CardGrant.find_by_hashid!(params.require(:id))
    @event = @card_grant.event
  end

end
