# frozen_string_literal: true

class MyController < ApplicationController
  skip_verify_authorized only: [:activities, :toggle_admin_activities, :cards, :missing_receipts_list, :missing_receipts_icon, :inbox, :reimbursements, :reimbursements_section, :reimbursements_icon, :tasks, :payroll, :pay, :feed, :organizations, :grants, :transactions, :spending]
  skip_before_action :signed_in_user, only: [:cards, :reimbursements]
  before_action :signed_in_or_unverified_user, only: [:cards, :reimbursements]
  before_action :set_reimbursement_reports, only: [:reimbursements, :reimbursements_section, :reimbursements_icon]

  def activities
    @before = params[:before] || Time.now
    # The admin homepage's "See all" passes `scope=everyone` to show everyone's
    # activity without changing the saved preference.
    @activities_scope = "everyone" if allowed_to?(:view_everyones_activity?, :staff) && params[:scope] == "everyone"
    if viewing_all_activities? || @activities_scope == "everyone"
      @activities = PublicActivity::Activity.all.before(@before).order(created_at: :desc).preloaded_for_feed.page(params[:page]).per(25)
    else
      @activities = PublicActivity::Activity.for_user(current_user).before(@before).order(created_at: :desc).preloaded_for_feed.page(params[:page]).per(25)
    end
  end

  def toggle_admin_activities
    cookies[:admin_activities] = cookies[:admin_activities] == "everyone" ? "myself" : "everyone"
    redirect_to my_activities_path
  end

  def cards
    unless signed_in?
      @stripe_cards = []
      return
    end

    @emburse_cards = current_user.emburse_cards.includes(:event)
    @stripe_cards = filtered_stripe_cards
    cookies[:my_cards_view] = params[:view] if params[:view].in?(%w[grid list])
    @view = cookies[:my_cards_view] || "grid"

    cards_by_event = @stripe_cards.includes(:card_grant, :user, :stripe_cardholder, personalization_design: { logo_attachment: :blob }, event: [:plan, { logo_attachment: :blob }]).group_by(&:event)
    # Organizations with the most active cards come first
    @cards_by_event = cards_by_event.sort_by { |event, cards| [-cards.count(&:active?), event.name.downcase] }.to_h
  end

  # Every organization the user is on, sortable, with the hidden ones: the
  # new homepage only lists the first few.
  def organizations
    service = StaticPageService::Index.new(current_user:)

    @events = service.events.to_a
    @visible_events, @hidden_events = @events.partition { |event| event.hidden_at.nil? }
    @active_card_counts = service.active_card_counts(@events)
    @organizer_positions = service.organizer_positions.not_hidden
    @show_event_reorder_tip = current_user.organizer_positions.where.not(sort_index: nil).none?
  end

  def grants
    # pre_authorization and card_grant_setting are for each past grant's state_text.
    grants = current_user.card_grants.includes(:ledger, :reimbursement_report, :pre_authorization, :card_grant_setting, stripe_card: :card_grant, event: { logo_attachment: :blob }).order(created_at: :desc)

    @invitations = grants.not_activated.to_a
    @active_grants = grants.activated.to_a
    @past_grants = grants.where.not(status: :active).to_a
  end

  # Every charge on the user's own cards, across organizations and grants.
  def transactions
    @transactions = StaticPageService::Home.card_transactions(current_user).page(params[:page]).per(50)
  end

  # The homepage's spending section, for one timeframe.
  def spending
    @timeframe = StaticPageService::Home.timeframe(params[:timeframe])
    start_date = StaticPageService::Home.start_date(@timeframe)

    @sources = BreakdownEngine::Sources.new(current_user, start_date:).run
    @merchants = BreakdownEngine::Merchants.new(current_user, start_date:).run
    @categories = BreakdownEngine::Categories.new(current_user, start_date:).run

    render partial: "static_pages/home/spending"
  end

  def tasks
    @tasks = current_user.tasks
    @incomplete_tasks = @tasks.incomplete.includes(:taskable)
    respond_to do |format|
      format.html
      format.json { render json: { count: @tasks.count } }
    end
  end

  def missing_receipts_list
    @missing = current_user.card_charges_missing_receipt
                           .order(datetime: :desc)
                           .preload(:tags, :hcb_code, linked_object: { stripe_card: { stripe_cardholder: :user } }, primary_ledger: [:event, { card_grant: :event }])

    if params[:preview].present?
      @missing_count = @missing.count
      @missing = @missing.limit(10)
    end

    if @missing.any?
      render :missing_receipts_list, layout: !request.xhr?
    else
      head :ok
    end
  end

  def missing_receipts_icon
    count = current_user.card_charges_missing_receipt.count

    emojis = {
      "🤡": 300,
      "💀": 200,
      "😱": 100
    }

    @missing_receipt_count = count
    @missing_receipt_emoji = emojis.find { |emoji, value| count >= value }&.first

    render :missing_receipts_icon, layout: false
  end

  # Soonest deadline first, then charges still pending, then charges that never
  # had a deadline; both undated groups newest first.
  INBOX_DUE_DATE_ORDER = Arel.sql(<<~SQL.squish)
    CASE WHEN ledger_items.receipt_due_at IS NOT NULL THEN 0 WHEN ledger_items.settled_at IS NULL THEN 1 ELSE 2 END,
    ledger_items.receipt_due_at ASC,
    ledger_items.datetime DESC
  SQL

  def inbox
    # The same pile card locking counts (its outstanding charges are the
    # settled, enforcement-era part of it), so the counts and the rows agree.
    pile = current_user.card_charges_missing_receipt
    @count = pile.count
    if CardLocking.enabled?
      @locking_count = current_user.card_locking_overdue_charges.count
      @locking_next_due_at = current_user.card_locking_next_due_at
    end
    @now = Time.current

    # Deadlines only exist (and are only explained elsewhere on this page) for
    # cardholders inside the card locking rollout, so don't group by them until
    # there's at least one to group.
    @groupable_by_due_date = CardLocking.enabled? && pile.where.not(receipt_due_at: nil).exists?
    @grouping =
      if @groupable_by_due_date
        params[:group].presence_in(["due_date", "card"]) || "due_date"
      else
        "card"
      end

    if @grouping == "due_date"
      # Counted over the whole pile, not the page, so a group spanning several
      # pages still reports its real size. Only the two columns the bucket reads.
      @due_date_group_counts = pile.select(:id, :receipt_due_at, :settled_at)
                                   .group_by { |item| helpers.receipt_due_group(item, now: @now) }
                                   .transform_values(&:count)
    end

    # What the ledger row renders (see ledger/_item): the card charge for the
    # merchant and the card (and its cardholder, for Ledger::ItemPolicy#cardholder?),
    # the HCB code for the upload affordances, the primary ledger's event (or its
    # card grant's) for the org name. Every item here is a card charge, so the
    # polymorphic linked_object can be preloaded through to the card.
    @items = pile.order(@grouping == "due_date" ? INBOX_DUE_DATE_ORDER : { datetime: :desc })
                 .preload(:tags, :hcb_code, linked_object: { stripe_card: { stripe_cardholder: :user } }, primary_ledger: [:event, { card_grant: :event }])
                 .page(params[:page]).per(safe_per(15))

    if @grouping == "due_date"
      # @items is already in due date order, so group_by preserves it.
      @due_date_groups = @items.group_by { |item| helpers.receipt_due_group(item, now: @now) }
    else
      @card_items = @items.group_by { |item| item.linked_object.stripe_card_id }
      @cards = StripeCard.where(id: @card_items.keys).includes(:event).order(created_at: :desc)
    end

    @mailbox_address = current_user.active_mailbox_address
    @receipts = Receipt.in_receipt_bin.with_attached_file.preload(:user, :suggested_pairings).where(user: current_user)

    if flash[:popover]
      @popover = flash[:popover]
      flash.delete(:popover)
    end
  end

  def reimbursements
    return unless signed_in?

    @sections = reimbursement_sections
    @payout_method = current_user.default_payout_method&.details
  end

  def reimbursements_section
    @section = params[:section].to_sym
    @date_column = @section == :mine ? :updated_at : :submitted_at
    @reports = reimbursement_sections.fetch(@section)
                                     .order(@date_column => :desc)
                                     .includes(:event, :payout_holding, user: { profile_picture_attachment: :blob })
    @amounts = Reimbursement::Report.amount_cents_by_id(Reimbursement::Report.where(id: @reports.map(&:id)))
  end

  def reimbursements_icon
    @reports_count = @my_reports.draft.or(@reports_to_review).count

    render :reimbursements_icon, layout: false
  end

  def payroll
    @jobs = current_user.jobs
    @payout_method = current_user.default_payout_method&.details
  end

  def pay
    @legal_entities = current_user.legal_entities

    if params[:legal_entity_id].present?
      selected = @legal_entities.find_by(id: params[:legal_entity_id])
      session[:legal_entity_id] = selected.id.to_s if selected
      return redirect_to my_pay_path
    end

    @legal_entity = @legal_entities.find_by(id: session[:legal_entity_id]) || current_user.personal_legal_entity
    session[:legal_entity_id] = @legal_entity.id

    @payout_method = @legal_entity.default_payout_method

    all_payments = @legal_entity.payments

    @stats = {
      deposited: all_payments.where(aasm_state: "successful").sum(:amount_cents),
      in_transit: all_payments.where(aasm_state: %w[pending_legal_entity under_review sent]).sum(:amount_cents),
      canceled: all_payments.where(aasm_state: "rejected").sum(:amount_cents)
    }

    @payments = all_payments.includes(:event, :payee, { payroll_invoice: { receipts: { file_attachment: :blob } } }, attempts: { payout: { ledger_item: { primary_ledger: :event } } }).order(created_at: :desc)
    @payments = @payments.search_purpose_and_event(params[:q]) if params[:q].present?
    @payments = @payments.where(aasm_state: %w[pending_legal_entity under_review sent]) if params[:status] == "in_transit"
    @payments = @payments.where(aasm_state: "successful") if params[:status] == "deposited"
    @payments = @payments.where(aasm_state: "rejected") if params[:status] == "canceled"
    @payments = @payments.page(params[:page] || 1).per(safe_per(10))

    @filter_options = [
      { key: "status", label: "Status", type: "select", options: %w[deposited in_transit canceled] }
    ]
    @has_filter = params[:status].present?

    @contractor_positions = Payroll::Position.joins(payee: { legal_entity: :legal_entity_users })
                                             .where(legal_entity_users: { user_id: current_user.id })
                                             .where(payees: { legal_entity_id: @legal_entity.id })
                                             .includes(:event, :invoices, payee: [:event, :legal_entity])
                                             .order(created_at: :desc)
                                             .load
    @tax_form_required = @contractor_positions.any? && !@legal_entity.completed_tax_form?
    # Approved invoices are represented by their payment in the history table
    # below, so only surface invoices still awaiting review here to avoid
    # duplicating information.
    @invoices = Payroll::Invoice.where(payroll_position: @contractor_positions)
                                .where(aasm_state: "submitted")
                                .includes(payroll_position: { payee: :event })
                                .order(created_at: :desc)
  end

  def feed
    @event_follows = current_user.event_follows.includes(event: { logo_attachment: :blob })
    @all_announcements = Announcement.published.where(event_id: @event_follows.select(:event_id)).order(published_at: :desc, created_at: :desc)
    @announcements = @all_announcements.includes(:event, author: { profile_picture_attachment: :blob }).page(params[:page]).per(10)
  end

  private

  def filtered_stripe_cards
    @q = params[:q].presence
    @status = params[:status].presence_in(%w[active inactive frozen canceled])
    @type = params[:type].presence_in(%w[virtual physical])
    @filter_applied = @status || @type

    stripe_cards = current_user.stripe_cards

    stripe_cards = case @status
                   when "active"
                     stripe_cards.active
                   when "inactive"
                     stripe_cards.inactive
                   when "frozen"
                     stripe_cards.frozen
                   when "canceled"
                     stripe_cards.canceled
                   else
                     stripe_cards
                   end

    stripe_cards = case @type
                   when "virtual"
                     stripe_cards.virtual
                   when "physical"
                     stripe_cards.physical
                   else
                     stripe_cards
                   end

    if @q
      stripe_cards = stripe_cards.left_joins(:card_grant).where(
        "stripe_cards.name ILIKE :q OR card_grants.purpose ILIKE :q",
        q: "%#{StripeCard.sanitize_sql_like(@q)}%"
      )
    end

    stripe_cards.order(
      Arel.sql("stripe_status = 'active' DESC"),
      Arel.sql("stripe_status = 'inactive' DESC")
    )
  end

  def set_reimbursement_reports
    return unless signed_in?

    @my_reports = current_user.reimbursement_reports
    # Managers can't approve their own reports, so those only appear under @my_reports
    @reports_assigned_to_me = current_user.assigned_reimbursement_reports.submitted.where.not(user: current_user)
    reviewing_events = Event::ReimbursementReviewer::OptIn.joins(:organizer_position).where(organizer_positions: { user_id: current_user.id }).select(:event_id)
    @unassigned_reports_to_review = Reimbursement::Report.submitted.where(event_id: reviewing_events, reviewer_id: nil).where.not(user: current_user)
    @reports_to_review = @reports_assigned_to_me.or(@unassigned_reports_to_review)
  end

  def reimbursement_sections
    {
      assigned: @reports_assigned_to_me,
      unassigned: @unassigned_reports_to_review,
      mine: @my_reports,
    }.transform_values do |reports|
      params[:q].present? ? reports.search(params[:q]) : reports
    end
  end

end
