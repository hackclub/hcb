# frozen_string_literal: true

require "net/http"

class StaticPagesController < ApplicationController
  skip_verify_authorized
  skip_before_action :signed_in_user, only: [:index, :mobile, :branding, :roles, :security]
  skip_before_action :redirect_to_onboarding, only: [:mobile, :branding, :roles, :security]

  after_action only: [:index, :branding, :roles, :security] do
    # Allow indexing home and public information pages
    response.delete_header("X-Robots-Tag")
  end

  def index
    return redirect_to first_index_path if current_user(allow_unverified: true)&.redirect_to_first_dashboard?

    return redirect_to auth_users_path(require_reload: true, signup: params[:signup]) unless signed_in?

    return render_home if current_user.new_homepage?

    @service = StaticPageService::Index.new(current_user:)

    # Load once and split in Ruby; the view previously re-queried (and
    # re-preloaded) the relation for each of any?/size/not_hidden/hidden.
    @events = @service.events.to_a
    @visible_events, @hidden_events = @events.partition { |event| event.hidden_at.nil? }

    @featured_events = featured_events

    @active_card_counts = @service.active_card_counts(@events)

    @organizer_positions = @service.organizer_positions.not_hidden
    @invites = @service.invites
    @invite_requests = @service.invite_requests
    @pending_card_grants = @service.pending_card_grants.to_a
    @activated_card_grants = @service.activated_card_grants.to_a
    @applications = @service.applications

    if viewing_all_activities?
      @activities = PublicActivity::Activity.all.order(created_at: :desc).preloaded_for_feed.page(params[:page]).per(25)
    else
      @activities = PublicActivity::Activity.for_user(current_user).order(created_at: :desc).preloaded_for_feed.page(params[:page]).per(25)
    end

    @show_event_reorder_tip = current_user.organizer_positions.where.not(sort_index: nil).none?

    @hcb_expansion = Rails.cache.read("hcb_acronym_expansions")&.sample || "Hack Club Buckaroos"
  end

  def admin_tools
    unless allowed_to?(:view_home_admin_tools?, :staff)
      redirect_to(root_path, flash: { error: "You are not authorized to visit this page." })
      return
    end

    # With the admin redesign, these tools live on the admin homepage.
    return redirect_to(home_admin_index_path) if Admin::SidebarLayout.enabled_for?(current_user)

    @transaction_volume = Rails.cache.fetch("admin/index/transaction_volume", expires_in: 1.hour) do
      CanonicalTransaction.included_in_stats.sum("abs(amount_cents)")
    end
  end

  def mobile
    if request.user_agent&.match("iPhone")
      redirect_to "https://apps.apple.com/us/app/hcb-by-hack-club/id6465424810", allow_other_host: true
    elsif request.user_agent&.match("Android")
      redirect_to "https://play.google.com/store/apps/details?id=com.hackclub.hcb", allow_other_host: true
    else
      redirect_to "https://hackclub.com/hcb", allow_other_host: true
    end
  end

  def branding
    @icons = [
      { name: "Icon Original", criteria: "The original HCB logo.", background: "smoke" },
      { name: "Icon Dark", criteria: "HCB logo in dark mode.", background: "black" }
    ]
    @event_name = signed_in? && current_user.events.first&.name || "Hack Pennsylvania"
    @event_slug = signed_in? && current_user.events.first&.slug || "hack-pennsylvania"

    render layout: "docs"
  end

  def roles
    # Ironically, don't put prefaces at the start of a hash here.
    # (It'll erroneously offset the title padding top calculation.)
    @perms = {
      Team: {
        "Invite a user": :manager,
        "Request removal of a user": :manager,
        "Cancel invite made by another user": :manager,
        "Cancel invite made by yourself": :manager,
        "Change another user's role": :manager,
      },
      Transfers: {
        Checks: {
          "Send a mailed check": :manager,
          "View a mailed check": :reader,
        },
        "Check deposits": {
          "Deposit a check": :member,
          "View a check deposit": :reader,
          "View images of a check deposit": :manager,
          _preface: "For depositing a check by taking a picture of it"
        },
        "ACH transfers": {
          "Send an ACH Transfer": :manager,
          "Cancel an ACH Transfer": :manager,
          "View an ACH Transfer": :reader,
          "View recipient's payment details": :manager,
        },
        "Account & routing numbers": {
          "View the organization's account & routing numbers": :manager
        },
        "HCB transfers": {
          "Create an HCB Transfer": :manager,
          "View an HCB Transfer": :reader
        },
        Payments: {
          "Send a payment": :manager,
          "Cancel a payment": :manager,
          "View a payment": :reader,
          "View the organization's recipients": :manager,
          "Add a recipient": :manager,
          "Edit or archive a recipient": :manager,
          _preface: "For paying people & vendors"
        },
        _preface: "As a general rule, only managers can create/modify financial transfers"
      },
      Contractors: {
        "View the list of contractors": :reader,
        "View a contractor's details, rate, and invoices": :reader,
        "Invite a contractor": :manager,
        "Approve or reject a contractor's invoice": :manager,
      },
      Cards: {
        "Order a card": :member,
        "Freeze/defrost your own card": :member,
        "Freeze/defrost another user's card": :manager,
        "Rename your own card": :member,
        "Rename another user's card": :manager,
        "View card expiration date": :reader,
      },
      Reimbursements: {
        "Get reimbursed through HCB": :member,
        "View reimbursement reports": :reader,
        "Review, approve, and reject reports": :manager,
      },
      Announcements: {
        "Create or delete an announcement": :manager,
        "Publish an announcement": :manager,
        "View announcements": :reader,
        "View followers": :reader,
        "Remove followers": :manager
      },
      "Google Workspace": {
        "Create an account": :manager,
        "Suspend an account": :manager,
        "Reset an account's password": :manager,
      },
      Documents: {
        "View documents": :reader
      },
      "Settings": {
        "View settings": :reader,
        "Edit settings": :manager,
      }
    }

    render layout: "docs"
  end

  def security
    render layout: "docs"
  end

  def suggested_pairings
    render partial: "static_pages/suggested_pairings", locals: {
      pairings: current_user.receipt_bin.suggested_receipt_pairings,
      current_slide: 0
    }
  end

  def receipt
    if params[:file] # Ignore if no files were uploaded
      ::ReceiptService::Create.new(
        uploader: current_user,
        attachments: params[:file],
        upload_method: params[:upload_method]
      ).run!

      if params[:show_link]
        flash[:success] = { text: "#{"Receipt".pluralize(params[:file].length)} added!", link: hcb_code_path(@hcb_code), link_text: "View" }
      else
        flash[:success] = "#{"Receipt".pluralize(params[:file].length)} added!"
      end
    end

    return redirect_to url_from(params[:redirect_url]) || root_path if params[:redirect_url]

    redirect_back

  rescue => e
    Rails.error.report(e)

    flash[:error] = e.message
    return redirect_to url_from(params[:redirect_url]) || root_path if params[:redirect_url]

    redirect_back
  end

  def stripe_charge_lookup
    authorize! :staff, to: :look_up_stripe_charges?

    charge_id = params[:id]
    @payment = Invoice.find_by(stripe_charge_id: charge_id)

    # No invoice with that charge id? Maybe we can find a donation payment with that charge?
    # Donations don't store charge id, but they store payment intent, and we can link it with the charge's payment intent on stripe
    unless @payment
      payment_intent_id = StripeService::Charge.retrieve(charge_id)["payment_intent"]
      # Some charges have no payment intent, and neither do some donations, so a nil would match the wrong donation
      @payment = Donation.find_by(stripe_payment_intent_id: payment_intent_id) if payment_intent_id
    end

    return head :not_found unless @payment

    @event = @payment.event

    render json: {
      event_id: @event.id,
      event_name: @event.name,
      payment_type: @payment.class.name,
      payment_id: @payment.id
    }
  rescue StripeService::InvalidRequestError
    head :not_found
  end

  private

  # The new homepage: an overview of the user's own spending, with their to-dos,
  # grants and a few organizations. Organizations and grants past what fits
  # here have their own pages (/my/organizations, /my/grants).
  def render_home
    @home = StaticPageService::Home.new(current_user:)
    index_service = StaticPageService::Index.new(current_user:)

    @visible_events = index_service.events.not_hidden.limit(StaticPageService::Home::ORGANIZATIONS_LIMIT + 1).to_a
    @events_count = current_user.events.count
    @active_card_counts = index_service.active_card_counts(@visible_events)

    @invites = index_service.invites
    @invite_requests = index_service.invite_requests
    @applications = index_service.applications
    @featured_events = featured_events

    render :home
  end

  # A few public organizations, for the teenagers' Explore section (static_pages/index/_explore).
  def featured_events
    return [] unless current_user.is_teenager?

    featured_event_ids = %w[org_MpJurQ org_Y0zun7 org_Y1ZuDz org_DyuReR org_Jounxy org_0zuXDP org_1Zu4Jr org_5Gu7Lo org_E1uGdn org_G3uq7b]

    Event.where_public_id(featured_event_ids)
         .where(is_public: true, is_indexable: true)
         .preload(:event_tags, *StaticPageService::Index::EVENT_CARD_PRELOADS)
         .to_a
         .sample(3)
  end

end
