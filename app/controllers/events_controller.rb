# frozen_string_literal: true

class EventsController < ApplicationController
  TRANSACTIONS_PER_PAGE = 75
  DONATIONS_PER_PAGE = 25

  SETTINGS_TABS = %w[details donations reimbursements card_grants tags affiliations features integrations audit_log admin].freeze

  TREE_GUIDES = /\A[01]{0,#{Event::MAX_PARENT_DEPTH}}\z/

  include SetEvent
  include SetLedgerFilters

  include Rails::Pagination
  before_action :set_event, except: [:index]
  before_action :set_ledger_filters, only: [:ledger]
  before_action :set_transaction_filters, only: [:transactions, :transactions_list]
  before_action except: [:show, :index] do
    render_back_to_tour @organizer_position, :welcome, event_path(@event)
  end
  skip_before_action :signed_in_user
  before_action :set_event_follow, only: [:show, :transactions, :announcement_overview]

  before_action :redirect_to_onboarding, unless: -> { @event&.is_public? }
  before_action :set_timeframe, only: [:merchants_chart, :categories_chart, :tags_chart, :users_chart, :money_flow_chart]

  helper_method :settings_tab_available?

  # GET /events
  def index
    authorize! Event
    respond_to do |format|
      format.json do
        events =
          @current_user
          .events
          .with_attached_logo
          .preload(:config, :plan)
          .reorder("organizer_positions.sort_index ASC", "events.id ASC")
          .strict_loading
          .map { |event| serialize_event(event, member: true) }

        if allowed_to?(:list_every_organization?, Event)
          events.concat(
            Event
              .excluding(@current_user.events)
              .with_attached_logo
              .preload(:config, :plan)
              .strict_loading
              .map { |event| serialize_event(event, member: false) }
          )
        end

        render json: events
      end
      format.html { redirect_to root_path }
    end
  end

  # GET /events/1
  def show
    begin
      authorize! @event
    rescue Authz::NotAuthorized
      return redirect_to root_path, flash: { error: "We couldn’t find that organization!" }
    end

    # The Insights timeframe links only navigate their own frame, so there's
    # no need to render the rest of the page for them.
    return render partial: "events/home/insights", locals: { event: @event } if turbo_frame_request_id == "insights"

    render_tour @organizer_position, :welcome
    @requesting_call = params[:request_call] == "true" && allowed_to?(:request_call?, @event)
  end

  def transaction_heatmap
    authorize! @event
    heatmap_engine_response = BreakdownEngine::Heatmap.new(@event).run

    @heatmap = heatmap_engine_response[:heatmap]
    @maximum_positive_change = heatmap_engine_response[:maximum_positive_change]
    @maximum_negative_change = heatmap_engine_response[:maximum_negative_change]
    @past_year_transactions_count = heatmap_engine_response[:transactions_count]

    render partial: "events/home/heatmap", locals: { heatmap: @heatmap, event: @event }
  end

  def merchants_chart
    authorize! @event

    @merchants = BreakdownEngine::Merchants.new(@event, start_date: @start_date, end_date: @end_date).run

    render partial: "events/home/merchants_chart", locals: { timeframe: params[:timeframe] }
  end

  def categories_chart
    authorize! @event

    @categories = BreakdownEngine::Categories.new(@event, start_date: @start_date, end_date: @end_date).run

    render partial: "events/home/categories_chart", locals: { timeframe: params[:timeframe] }
  end

  def balance_chart
    authorize! @event

    render partial: "events/home/balance_chart"
  end

  def balance_transactions
    authorize! @event

    # The newest rows of the organization's ledger, unfiltered: the same
    # visibility rule as the ledger page, pending items first.
    @recent_transactions = Ledger::Query.new(SetLedgerFilters::VISIBLE)
                                        .execute(ledgers: [@event.ledger])
                                        .limit(6)

    render partial: "events/home/balance_transactions", locals: { heatmap: @heatmap, event: @event }
  end

  def team_stats
    authorize! @event

    organizers = @event.organizer_positions.joins(:user)
    @organizer_count = organizers.count
    @organizers = organizers.includes(user: { profile_picture_attachment: :blob }).order(Arel.sql("CONCAT(preferred_name, full_name) ASC")).limit(10).to_a

    render partial: "events/home/team_stats", locals: { merchants: @merchants, categories: @categories, event: @event }
  end

  def recent_activity
    authorize! @event

    @activities = PublicActivity::Activity.for_event(@event).order(created_at: :desc).preloaded_for_feed.first(7)

    render partial: "events/home/recent_activity", locals: { merchants: @merchants, categories: @categories, event: @event }
  end

  def tags_chart
    authorize! @event

    @tags = BreakdownEngine::Tags.new(@event, start_date: @start_date, end_date: @end_date).run

    render partial: "events/home/tags_chart", locals: { tags: @tags, timeframe: params[:timeframe], event: @event }
  end

  def users_chart
    authorize! @event

    @users = BreakdownEngine::Users.new(@event, start_date: @start_date, end_date: @end_date).run

    render partial: "events/home/spenders_chart", locals: { users: @users, timeframe: params[:timeframe], event: @event }
  end

  def money_flow_chart
    authorize! @event

    unless allowed_to?(:view_income_and_expenses?, @event)
      return render html: helpers.turbo_frame_tag("money_flow")
    end

    cache_key = ["money_flow", @event.id, @start_date&.to_date, @end_date&.to_date]
    @money_flow = Rails.cache.fetch(cache_key, expires_in: 5.minutes) do
      BreakdownEngine::MoneyFlow.new(@event, start_date: @start_date, end_date: @end_date).run
    end

    render partial: "events/home/money_flow_chart", locals: { money_flow: @money_flow, event: @event, start_date: @start_date&.to_date, end_date: (@end_date.to_date if @start_date) }
  end

  def stats
    authorize! @event
    @ledger = @event.ledger
  end

  def transactions
    maybe_pending_invite = OrganizerPositionInvite.pending.find_by(user: current_user, event: @event)

    if maybe_pending_invite.present?
      skip_verify_authorized!
      return redirect_to maybe_pending_invite
    end

    begin
      authorize! @event
    rescue Authz::NotAuthorized
      return redirect_to root_path, flash: { error: "We couldn’t find that organization!" }
    end

    if flash[:popover]
      @popover = flash[:popover]
      flash.delete(:popover)
    end
  end

  def transactions_list
    begin
      authorize! @event
    rescue Authz::NotAuthorized
      return redirect_to root_path, flash: { error: "We couldn’t find that organization!" }
    end

    set_cacheable

    @order_by = allowed_to?(:order_transactions?, @event) && params[:order_by] || "date"

    @pending_transactions = _show_pending_transactions
    @all_transactions = TransactionGroupingEngine::Transaction::All.new(
      event_id: @event.id,
      search: params[:q],
      tag_id: @tag&.id,
      revenue: @direction == "revenue",
      expenses: @direction == "expenses",
      minimum_amount: @minimum_amount,
      maximum_amount: @maximum_amount,
      user: @user,
      start_date: @start_date,
      end_date: @end_date,
      missing_receipts: @missing_receipts,
      category: @category,
      merchant: @merchant,
      order_by: @order_by.to_sym,
      subledger: @subledger
    ).run

    if (@minimum_amount || @maximum_amount) && !allowed_to?(:view_verification_deposits?, @event)
      @all_transactions.reject!(&:likely_account_verification_related?)
    end

    TransactionGroupingEngine::Transaction::FilterTypePreloader.new(
      settled_transactions: @all_transactions,
      type: @type
    ).run!

    type_results = self.class.filter_transaction_type(@type, settled_transactions: @all_transactions, pending_transactions: @pending_transactions)
    @all_transactions = type_results[:settled_transactions]
    @pending_transactions = type_results[:pending_transactions]

    page = (params[:page] || 1).to_i
    per_page = safe_per(TRANSACTIONS_PER_PAGE)

    @transactions = Kaminari.paginate_array(@all_transactions).page(page).per(per_page)
    TransactionGroupingEngine::Transaction::AssociationPreloader.new(transactions: @transactions, event: @event).run!

    render layout: !turbo_frame_request? && allowed_to?(:view_transactions_list_as_page?, @event)
  end

  def balance_by_date
    authorize! @event

    max = [365, (Date.today - @event.created_at.to_date).to_i + 5].min

    balance_by_date = Rails.cache.fetch("ledger_balance_by_date_#{@event.id}", expires_in: 5.minutes) do
      # The chart starts at zero, so a balance that dipped below it is drawn at zero
      @event.ledger.balance_by_date.transform_values { |cents| [cents, 0].max }
    end

    balance_by_date[0.days.ago.to_date] = @event.balance_v2_cents

    begin
      if (balance_by_date[max.days.ago.to_date] || balance_by_date[balance_by_date.keys.first]) > balance_by_date[0.days.ago.to_date]
        balance_trend = "down"
      else
        balance_trend = "up"
      end
    rescue
      balance_trend = "up"
    end

    render json: {
      balanceByDate: balance_by_date,
      balanceTrend: balance_trend
    }
  end

  def team
    authorize! @event

    case params[:filter]
    when "members"
      @filter = "member"
    when "managers"
      @filter = "manager"
    when "readers"
      @filter = "reader"
    when "active_teenagers"
      @filter = "active_teenagers" if allowed_to?(:filter_active_teenagers?, @event)
    end

    @q = params[:q] || ""

    cookies[:team_view] = params[:view] if params[:view]
    @view = cookies[:team_view] || "grid"

    @all_positions = @event.organizer_positions
                           .joins(:user)
    @all_positions = @all_positions.where(allowed_to?(:search_by_email?, @event) ? "users.full_name ILIKE :query OR users.preferred_name ILIKE :query OR users.email ILIKE :query" : "users.preferred_name ILIKE :query", query: "%#{User.sanitize_sql_like(@q)}%")
                                   .order(created_at: :desc)
    if @filter == "active_teenagers"
      @all_positions = @all_positions.where(user: User.active_teenager)
    elsif @filter
      @all_positions = @all_positions.where(role: @filter)
    end
    @positions = @all_positions.includes(:event, :fiscal_sponsorship_contract, user: { profile_picture_attachment: :blob }, organizer_position_invite: [:event, :sender, :user]).page(params[:page]).per(safe_per(@view == "list" ? 20 : 10))

    user_ids = @positions.map(&:user_id)
    @active_card_counts = StripeCard.active.where(event: @event).joins(:stripe_cardholder).where(stripe_cardholders: { user_id: user_ids }).group("stripe_cardholders.user_id").count
    @pending_removal_position_ids = OrganizerPositionDeletionRequest.under_review.where(organizer_position_id: @positions.map(&:id)).pluck(:organizer_position_id)
    if @positions.any? { |position| allowed_to?(:view_last_active?, position) }
      session_last_seen_at = User::Session.not_impersonated.where(user_id: user_ids).group(:user_id).maximum(:last_seen_at)
      token_last_used_at = ApiToken.from_trusted_application.where(user_id: user_ids).group(:user_id).maximum(:last_used_at)
      @last_seen_at_by_user_id = user_ids.index_with { |id| [session_last_seen_at[id], token_last_used_at[id]].compact.max }
    end

    if @event.parent
      # `ancestor_organizer_positions` covers this organization as well as its
      # ancestors, so both halves come from the one query. The avatars are
      # preloaded because every user here is rendered as a `user_mention`.
      ops = @event.ancestor_organizer_positions.includes(user: { profile_picture_attachment: :blob })
      direct_ops, ancestor_ops = ops.partition { |op| op.event_id == @event.id }
      direct_roles = direct_ops.to_h { |op| [op.user_id, op.role] }

      @indirect_access = ancestor_ops.group_by(&:user).filter_map do |user, user_ops|
        # Inheriting from an ancestor is all-or-nothing (see
        # Authz::Membership): managers inherit their full role,
        # everyone else only inherits read access.
        inherited_role = user_ops.any?(&:manager?) ? "manager" : "reader"

        # Someone with their own position here is already in the team list
        # below, so only mention them when what they inherit outranks it.
        direct_role = direct_roles[user.id]
        next if direct_role && OrganizerPosition.roles[direct_role] >= OrganizerPosition.roles[inherited_role]

        [user, inherited_role]
      end.sort_by { |user, role| [-OrganizerPosition.roles[role], user.name.to_s] }.to_h
    end

    @invites = @event.organizer_position_invites.pending.includes(:sender, :user)
    @invite_requests = @event.organizer_position_invite_requests.pending.includes(link: :event, requester: { profile_picture_attachment: :blob })
    @invite_links = @event.organizer_position_invite_links.active
  end

  # GET /events/1/edit
  def edit
    authorize! @event
    return redirect_to edit_event_path(@event.slug, tab: "details") unless settings_tab_available?(params[:tab])

    prepare_settings_tab(params[:tab])

    render :edit, layout: !@frame
  end

  def permit_merchant
    authorize! @event

    merchant_lock = @event.card_grant_setting.merchant_lock
    if merchant_lock.include?(params[:merchant])
      flash[:error] = "Merchant is already permitted."
      redirect_back fallback_location: edit_event_path(@event.slug, tab: "card_grants") and return
    end

    merchant_lock << params[:merchant]
    @event.card_grant_setting.save!

    flash[:success] = "Merchant successfully permitted."
    redirect_back fallback_location: edit_event_path(@event.slug, tab: "card_grants")
  end

  # PATCH/PUT /events/1
  def update
    authorize! @event

    # have to use `fixed_event_params` because `event_params` seems to be a constant
    fixed_event_params = event_params
    fixed_user_event_params = user_event_params

    process_hidden_param!(fixed_event_params)
    process_hidden_param!(fixed_user_event_params)

    plan_param = allowed_to?(:change_admin_settings?, @event) ? fixed_event_params[:plan] : nil
    fixed_event_params.delete(:plan)

    begin
      # One transaction, so reviewer toggles are rolled back if the rest of the form doesn't save
      updated = Event.transaction do
        if (reviewer_position_ids = params.dig(:event, :reimbursement_reviewer_position_ids)) && !@event.update_reimbursement_reviewers(reviewer_position_ids)
          @settings_tab = "reimbursements"
          raise ActiveRecord::Rollback
        end

        @event.update(allowed_to?(:change_admin_settings?, @event) ? fixed_event_params : fixed_user_event_params) || raise(ActiveRecord::Rollback)
      end

      if updated
        # Read these before the plan change below: `mark_inactive!` reloads
        # the event, which clears `saved_changes`.
        settings_changes = tracked_settings_changes
        frozen_before_plan_change = @event.financially_frozen?
        frozen_by_plan = false

        if plan_param && plan_param != (old_plan_type = @event.plan&.type)
          @event.plan.mark_inactive!(plan_param) # deactivate old plan and replace it
          settings_changes["plan"] = [old_plan_type, plan_param]

          # A read-only plan freezes the organization as part of `mark_inactive!`
          safe_plan_class = allowed_plan_class(plan_param)
          if !frozen_before_plan_change && safe_plan_class&.new&.writeable? == false
            if settings_changes.dig("financially_frozen", 0)
              # Unfrozen by this form, then frozen again by the plan: no net change
              settings_changes.delete("financially_frozen")
            else
              settings_changes["financially_frozen"] = [false, true]
              frozen_by_plan = true
            end
          end
        end

        record_settings_activity(settings_changes, via_plan: frozen_by_plan)

        # The autosave caller (inline header crop) does not edit
        # `description`, so returning early skips the NewMissionStatement prompt
        # and flash redirect intentionally.
        return head :no_content if params[:autosave] == "true"

        if @event.description_previously_changed? && @event.description.present?
          announcement = Announcement::Templates::NewMissionStatement.new(
            event: @event,
            author: current_user
          ).create

          flash[:success] = {
            text: "Organization successfully updated.",
            link: edit_announcement_path(announcement),
            link_text: "Create an announcement for your new mission!"
          }
        else
          flash[:success] = "Organization successfully updated."
        end

        if params[:event][:tab].present?
          redirect_to edit_event_path(@event.slug, tab: params[:event][:tab])
        else
          redirect_back_or_to edit_event_path(@event.slug)
        end
      elsif params[:autosave] == "true"
        render json: { errors: @event.errors.full_messages }, status: :unprocessable_content
      else
        # Only the donation settings forms submit a `tab`. Anything else,
        # including a tab this user or organization can't use (see
        # `settings_tab_available?`), falls back to the details tab.
        tab = params.dig(:event, :tab)
        prepare_settings_tab(settings_tab_available?(tab) ? tab : "details")
        render :edit, status: :unprocessable_content
      end
    rescue Errors::InvalidStripeCardLogoError => e
      flash[:error] = e.message
      redirect_back_or_to edit_event_path(@event.slug)
    end
  end

  # DELETE /events/1
  def destroy
    authorize! @event

    @event.destroy
    flash[:success] = "Organization successfully deleted."
    redirect_to root_path
  end

  def toggle_fee_waiver_eligible
    authorize! @event

    @event.update!(fee_waiver_eligible: !@event.fee_waiver_eligible)

    redirect_back fallback_location: event_promotions_path(@event)
  end

  def emburse_card_overview
    authorize! @event
    @emburse_cards = @event.emburse_cards.includes(user: [:profile_picture_attachment])
    @emburse_card_requests = @event.emburse_card_requests.includes(creator: :profile_picture_attachment)
    @emburse_transfers = @event.emburse_transfers
    @emburse_transactions = @event.emburse_transactions.order(transaction_time: :desc).where.not(transaction_time: nil).includes(:emburse_card)

    @sum = @event.emburse_balance
  end

  def announcement_overview
    authorize! @event

    @announcement = Announcement.new
    @announcement.event = @event

    if allowed_to?(:view_announcement_drafts?, @event)
      @all_announcements = Announcement.saved.where(event: @event).order(published_at: :desc, created_at: :desc)
    else
      @all_announcements = Announcement.published.where(event: @event).order(published_at: :desc, created_at: :desc)
    end
    @announcements = @all_announcements.includes(author: { profile_picture_attachment: :blob }).page(params[:page]).per(10)

    @monthly_announcement = Announcement.monthly_for(Date.today).where(event: @event).first
  end

  before_action(only: :feed) { request.format = :atom }

  def feed
    authorize! @event
    @announcements = @event.announcements.published.includes(:author).order(published_at: :desc, created_at: :desc)
    @updated_at = @announcements.maximum(:updated_at)
  end

  def card_overview
    authorize! @event

    @status = %w[active inactive frozen canceled].include?(params[:status]) ? params[:status] : nil
    @type = %w[virtual physical].include?(params[:type]) ? params[:type] : nil
    @q = params[:q].presence

    cookies[:card_overview_view] = params[:view] if params[:view]
    @view = cookies[:card_overview_view] || "grid"

    event_cards = @event.stripe_cards.where.missing(:card_grant).joins(:stripe_cardholder, :user)
    all_stripe_cards = event_cards

    # Derived from cards rather than @event.users so removed members' cards stay filterable
    cardholders = User.where(id: event_cards.select("stripe_cardholders.user_id"))
    sorted_cardholders = cardholders.sort_by(&:name)
    # Public ids, since slugs are built from the name a user signed up with
    @user = cardholders.find_by_public_id(params[:user]) if params[:user]
    @filter_options = [
      { key: "status", label: "Status", type: "select", options: [["Active", "active"], ["Inactive", "inactive"], ["Frozen", "frozen"], ["Canceled", "canceled"]] },
      { key: "type", label: "Type", type: "select", options: [["Virtual", "virtual"], ["Physical", "physical"]] },
      { key: "user", label: "Cardholder", type: "select", options: sorted_cardholders.map { |u| [u.name, u.public_id] } },
    ]
    @has_filter = helpers.check_filters?(@filter_options, params)

    @organizer_position = OrganizerPosition.find_by(event: @event, user: current_user)

    all_stripe_cards = all_stripe_cards.where(user: { id: @user&.id }) if params[:user]

    if @q
      # Last four digits are hidden from non-organizers, so they must not be searchable either
      searchable = allowed_to?(:view_card_number?, @event) ? "stripe_cards.name ILIKE :q OR stripe_cards.last4 ILIKE :q" : "stripe_cards.name ILIKE :q"
      all_stripe_cards = all_stripe_cards.where(searchable, q: "%#{StripeCard.sanitize_sql_like(@q)}%")
    end

    all_stripe_cards = case @status
                       when "active"
                         all_stripe_cards.active
                       when "inactive"
                         all_stripe_cards.inactive
                       when "frozen"
                         all_stripe_cards.frozen
                       when "canceled"
                         all_stripe_cards.canceled
                       else
                         all_stripe_cards
                       end

    all_stripe_cards = case @type
                       when "virtual"
                         all_stripe_cards.virtual
                       when "physical"
                         all_stripe_cards.physical
                       else
                         all_stripe_cards
                       end

    page = (params[:page] || 1).to_i
    per_page = safe_per(18)
    grouped = !(params[:user] || @q)

    all_stripe_cards = all_stripe_cards.includes(:card_grant, personalization_design: { logo_attachment: :blob }, user: { profile_picture_attachment: :blob }, stripe_cardholder: :user)
                                       .order("stripe_status asc, created_at desc")

    if current_user.present?
      @stripe_cards = all_stripe_cards.where.not(stripe_cardholder: current_user.stripe_cardholder)
      @user_stripe_cards = all_stripe_cards.where(stripe_cardholder: current_user.stripe_cardholder)
    else
      @stripe_cards = all_stripe_cards
      @user_stripe_cards = StripeCard.none
    end

    display_cards = [
      @user_stripe_cards.active,
      @stripe_cards.active,
      @user_stripe_cards.deactivated,
      @stripe_cards.deactivated
    ].flatten

    @paginated_stripe_cards = Kaminari.paginate_array(display_cards).page(page).per(per_page)

    if grouped
      # The viewer's own cards come first, then cardholders with the most active cards
      user_groups = display_cards
                    .group_by(&:user)
                    .reject { |user, _| user.nil? }
                    .sort_by { |user, cards| [user == current_user ? 0 : 1, -cards.count(&:active?), user.name.to_s.downcase] }

      @paginated_user_groups = Kaminari.paginate_array(user_groups).page(page).per(10)
      @cards_by_user = @paginated_user_groups.to_h
    end
  end

  def async_balance
    authorize! @event

    render :async_balance, layout: false
  end

  def async_sub_organization_balance
    authorize! @event

    sub_organizations = filtered_sub_organizations

    # A filter narrows the stat to the matching sub-organizations. Otherwise it
    # rolls up the whole visible tree, so money nested several levels down is
    # counted without having to expand every branch to find it.
    @balance_cents =
      if @has_filter || (params[:q] || params[:search]).present?
        sub_organizations.to_a.sum(&:balance_available_v2_cents)
      else
        sub_organization_ledger_balances(visible_descendant_ids).values.sum
      end

    render :async_sub_organization_balance, layout: false
  end

  def async_sub_organization_balances
    authorize! @event

    events = Event.where_public_id(params[:ids]).where(id: visible_descendant_ids).to_a

    children = Event.where(id: visible_descendant_ids).pluck(:id, :parent_id)
                    .group_by(&:last).transform_values { |pairs| pairs.map(&:first) }
    subtrees = events.to_h { |event| [event.id, subtree_ids(event.id, children)] }
    ledger_balances = sub_organization_ledger_balances(events.map(&:id) + subtrees.values.flatten)

    balances = events.to_h do |event|
      amounts = { balance: helpers.render_money(ledger_balances[event.id]) }

      # Only the descendants this user can see, so a private branch's money
      # isn't revealed through its parent's row. A row with none keeps its dash.
      if subtrees[event.id].any?
        amounts[:sub_organization_balance] = helpers.render_money(ledger_balances.values_at(*subtrees[event.id]).compact.sum)
      end

      [event.public_id, amounts]
    end

    render json: balances
  end

  def account_number
    if @event.column_account_number.present?
      column_transactions = CanonicalTransaction.where(
        transaction_source_type: "RawColumnTransaction",
        transaction_source_id: RawColumnTransaction.where("column_transaction->>'account_number_id' = '#{@event.column_account_number.column_id}'").select(:id)
      )
      @ledger = @event.ledger
      # The column-transaction narrowing has no expression in Ledger::Query, so
      # it chains onto the executed relation. Everything the query does own —
      # pending first, the rest newest first — still comes from the query, which
      # is the whole point of going through it for the parts that do fit.
      @ledger_items = Ledger::Query.new({ linked_object_type: nil })
                                   .execute(ledgers: [@ledger])
                                   .where(id: column_transactions.select(:ledger_item_id))
                                   .page((params[:page] || 1).to_i).per(safe_per(25))
    end

    authorize! @event
  end

  # The account number page doesn't send the account number until someone clicks
  # the eye beside it, the same way a card's number and CVC are shown. The eye
  # asks for a turbo stream, and the stream fills in both places the number is
  # shown (inline on the page and in the account numbers modal), so they agree on
  # whether it's showing. Clicking the eye again hides it the same way.
  def reveal_account_number
    authorize! @event, to: :account_number?

    unless request.format.turbo_stream? && @event.column_account_number.present?
      return redirect_to account_number_event_path(@event)
    end

    revealed = params[:show_details] == "true"
    render turbo_stream: [
      turbo_stream.replace("account_number_reveal", partial: "events/account_number_reveal", locals: { frame_id: "account_number_reveal", revealed:, tooltip_direction: :n }),
      turbo_stream.replace("account_number_modal_reveal", partial: "events/account_number_reveal", locals: { frame_id: "account_number_modal_reveal", revealed:, tooltip_direction: :s })
    ]
  end

  def g_suite_overview
    authorize! @event

    @g_suite = @event.g_suites.first
    @waitlist_form_submitted = GWaitlistTable.all(filter: "{OrgID} = '#{@event.id}'").any? unless Flipper.enabled?(:google_workspace, @event) || Rails.env.development?

    if @g_suite.present?
      @results = GSuiteService::Verify.new(g_suite_id: @g_suite.id).results(skip_g_verify: true)

      unless @g_suite.verification_error?
        # If we're not in an error state, then we don't want to show the
        # "checklist-style" with the strike-through. Setting the results to false
        # will not strike-through the rows.
        @results = @results.transform_values { false }
      end
    end
  end

  def g_suite_create
    authorize! @event

    GSuiteService::Create.new(
      current_user:,
      event_id: @event.id,
      domain: params[:domain]
    ).run

    redirect_to event_g_suite_overview_path(event_id: @event.slug)
  rescue => e
    redirect_to event_g_suite_overview_path(event_id: @event.slug), flash: { error: e.message }
  end

  def g_suite_verify
    authorize! @event

    GSuiteService::MarkVerifying.new(g_suite_id: @event.g_suites.first.id).run

    redirect_to event_g_suite_overview_path(event_id: @event.slug)
  end

  def donation_overview
    authorize! @event

    # The search query name was historically `search`. It has since been renamed
    # to `q`. This following line retains backwards compatibility.
    params[:q] ||= params[:search]

    relation = @event.donations.not_pending.includes(:recurring_donation)

    @stats = {
      deposited: relation.succeeded_and_not_refunded.sum(:amount),
    }

    if params[:filter] == "refunded"
      relation = relation.refunded
    else
      relation = relation.succeeded_and_not_refunded
    end

    if params[:q].present?
      # A donor's email is never shown to non-organizers, and an anonymous
      # donor's name and email are still stored, so a search that matched
      # either would reveal them to anyone who can see this page. Only viewers
      # who can already see those details (the view gates them on
      # `view_donor_details?` too) get those matches.
      relation = if allowed_to?(:view_donor_details?, @event)
                   relation.search_name(params[:q])
                 else
                   relation.public_search_name(params[:q]).where(anonymous: false)
                 end
    end

    page = (params[:page] || 1).to_i
    per_page = safe_per(DONATIONS_PER_PAGE)

    @all_donations = relation.order(created_at: :desc)

    @recurring_donations = @event.recurring_donations.includes(:donations).active.order(created_at: :desc)

    @donations = @all_donations.includes(ledger_item: { primary_ledger: :event }).page(page).per(per_page)

    @recurring_donations_monthly_sum = @recurring_donations.sum(0) { |donation| donation[:amount] }

  end

  def payments
    authorize! @event
    params[:q] ||= params[:search]

    # The search query name was historically `search`. It has since been renamed
    # to `q`. This following line retains backwards compatibility.
    @payments = @event.payments.includes(:payee)
    @ach_transfers = @event.ach_transfers.where.missing(:payment_attempt)
    @paypal_transfers = @event.paypal_transfers
    @wires = @event.wires.where.missing(:payment_attempt)
    @wise_transfers = @event.wise_transfers.where.missing(:payment_attempt)
    @checks = @event.checks.includes(:lob_address)
    @increase_checks = @event.increase_checks.where.missing(:payment_attempt)
    @disbursements = @event.outgoing_disbursements.includes(:destination_event)

    @disbursements = @disbursements.not_card_grant_related

    wire_cents = wire_cents_by_state(@wires)
    @stats = {
      deposited: @ach_transfers.deposited.sum(:amount) + @checks.deposited.sum(:amount) + @increase_checks.deposited.sum(:amount) + @disbursements.fulfilled.pluck(:amount).sum + @paypal_transfers.deposited.sum(:amount_cents) + wire_cents["deposited"] + @wise_transfers.deposited.map(&:usd_amount_cents_or_quoted).compact.sum + @payments.where(aasm_state: "successful").sum(:amount_cents),
      in_transit: @ach_transfers.in_transit.sum(:amount) + @checks.in_transit_or_in_transit_and_processed.sum(:amount) + @increase_checks.in_transit.sum(:amount) + @disbursements.reviewing_or_processing.sum(:amount) + @paypal_transfers.approved.or(@paypal_transfers.pending).sum(:amount_cents) + wire_cents["approved"] + wire_cents["pending"] + @wise_transfers.approved.or(@wise_transfers.pending).or(@wise_transfers.sent).map(&:usd_amount_cents_or_quoted).compact.sum + @payments.where(aasm_state: %w[pending_legal_entity under_review sent]).sum(:amount_cents),
      canceled: @ach_transfers.rejected.sum(:amount) + @checks.canceled.sum(:amount) + @increase_checks.canceled.sum(:amount) + @disbursements.rejected.sum(:amount) + @paypal_transfers.rejected.sum(:amount_cents) + wire_cents["rejected"] + @wise_transfers.rejected.or(@wise_transfers.failed).map(&:usd_amount_cents_or_quoted).compact.sum + @payments.where(aasm_state: "rejected").sum(:amount_cents)
    }

    # Support legacy filter param for backward compatibility
    params[:status] ||= params[:filter] if params[:filter].present? && params[:status].blank?

    # Apply status filter
    @ach_transfers = @ach_transfers.in_transit if params[:status] == "in_transit"
    @ach_transfers = @ach_transfers.deposited if params[:status] == "deposited"
    @ach_transfers = @ach_transfers.rejected if params[:status] == "canceled"
    @ach_transfers = @ach_transfers.search_recipient(params[:q]) if params[:q].present?

    @checks = @checks.in_transit_or_in_transit_and_processed if params[:status] == "in_transit"
    @checks = @checks.deposited if params[:status] == "deposited"
    @checks = @checks.canceled if params[:status] == "canceled"
    @checks = @checks.search_recipient(params[:q]) if params[:q].present?

    @increase_checks = @increase_checks.in_transit if params[:status] == "in_transit"
    @increase_checks = @increase_checks.deposited if params[:status] == "deposited"
    @increase_checks = @increase_checks.canceled if params[:status] == "canceled"
    @increase_checks = @increase_checks.search_recipient(params[:q]) if params[:q].present?

    @disbursements = @disbursements.reviewing_or_processing if params[:status] == "in_transit"
    @disbursements = @disbursements.fulfilled if params[:status] == "deposited"
    @disbursements = @disbursements.rejected if params[:status] == "canceled"
    @disbursements = @disbursements.search_name(params[:q]) if params[:q].present?

    @paypal_transfers = @paypal_transfers.approved.or(@paypal_transfers.pending) if params[:status] == "in_transit"
    @paypal_transfers = @paypal_transfers.deposited if params[:status] == "deposited"
    @paypal_transfers = @paypal_transfers.rejected if params[:status] == "canceled"
    @paypal_transfers = search_recipients(@paypal_transfers) if params[:q].present?

    @wires = @wires.approved.or(@wires.pending) if params[:status] == "in_transit"
    @wires = @wires.deposited if params[:status] == "deposited"
    @wires = @wires.rejected if params[:status] == "canceled"
    @wires = search_recipients(@wires) if params[:q].present?

    @wise_transfers = @wise_transfers.approved.or(@wise_transfers.pending).or(@wise_transfers.sent) if params[:status] == "in_transit"
    @wise_transfers = @wise_transfers.deposited if params[:status] == "deposited"
    @wise_transfers = @wise_transfers.rejected.or(@wise_transfers.failed) if params[:status] == "canceled"
    @wise_transfers = search_recipients(@wise_transfers) if params[:q].present?

    @payments = @payments.where(aasm_state: %w[pending_legal_entity under_review sent]) if params[:status] == "in_transit"
    @payments = @payments.where(aasm_state: "successful") if params[:status] == "deposited"
    @payments = @payments.where(aasm_state: "rejected") if params[:status] == "canceled"
    @payments = search_recipients(@payments) if params[:q].present?

    # Apply transfer type filter
    all_transfers = [@increase_checks, @checks, @ach_transfers, @disbursements, @paypal_transfers, @wires, @wise_transfers, @payments]

    case params[:transfer_type]
    when "ach"
      all_transfers = [@ach_transfers]
    when "mailed_check"
      all_transfers = [@increase_checks, @checks]
    when "wise_transfer"
      all_transfers = [@wise_transfers]
    when "wire_transfer"
      all_transfers = [@wires]
    when "hcb_transfer"
      all_transfers = [@disbursements]
    when "paypal"
      all_transfers = [@paypal_transfers]
    when "payment"
      all_transfers = [@payments]
    end

    @transfers = Kaminari.paginate_array(all_transfers.flatten.sort_by { |o| o.created_at }.reverse!).page(params[:page]).per(safe_per(100))
    preload_transfer_rows(@transfers.reject { |transfer| transfer.is_a?(Payment) })

    @filter_options = transfer_filter_options
    helpers.validate_filter_options(@filter_options, params)
    @has_filter = helpers.check_filters?(@filter_options, params)
  end

  def transfers
    authorize! @event

    if Flipper.enabled?(:payments_contractors_refresh_2026_06_26, @event)
      redirect_to event_payments_path(@event)
      return
    end

    params[:q] ||= params[:search]

    @ach_transfers = @event.ach_transfers
    @paypal_transfers = @event.paypal_transfers
    @wires = @event.wires
    @wise_transfers = @event.wise_transfers
    @checks = @event.checks.includes(:lob_address)
    @increase_checks = @event.increase_checks
    @disbursements = @event.outgoing_disbursements.includes(:destination_event)

    @disbursements = @disbursements.not_card_grant_related

    wire_cents = wire_cents_by_state(@wires)
    @stats = {
      deposited: @ach_transfers.deposited.sum(:amount) + @checks.deposited.sum(:amount) + @increase_checks.deposited.sum(:amount) + @disbursements.fulfilled.pluck(:amount).sum + @paypal_transfers.deposited.sum(:amount_cents) + wire_cents["deposited"] + @wise_transfers.deposited.map(&:usd_amount_cents_or_quoted).compact.sum,
      in_transit: @ach_transfers.in_transit.sum(:amount) + @checks.in_transit_or_in_transit_and_processed.sum(:amount) + @increase_checks.in_transit.sum(:amount) + @disbursements.reviewing_or_processing.sum(:amount) + @paypal_transfers.approved.or(@paypal_transfers.pending).sum(:amount_cents) + wire_cents["approved"] + wire_cents["pending"] + @wise_transfers.approved.or(@wise_transfers.pending).or(@wise_transfers.sent).map(&:usd_amount_cents_or_quoted).compact.sum,
      canceled: @ach_transfers.rejected.sum(:amount) + @checks.canceled.sum(:amount) + @increase_checks.canceled.sum(:amount) + @disbursements.rejected.sum(:amount) + @paypal_transfers.rejected.sum(:amount_cents) + wire_cents["rejected"] + @wise_transfers.rejected.or(@wise_transfers.failed).map(&:usd_amount_cents_or_quoted).compact.sum
    }

    # Support legacy filter param for backward compatibility
    params[:status] ||= params[:filter] if params[:filter].present? && params[:status].blank?

    # Apply status filter
    @ach_transfers = @ach_transfers.in_transit if params[:status] == "in_transit"
    @ach_transfers = @ach_transfers.deposited if params[:status] == "deposited"
    @ach_transfers = @ach_transfers.rejected if params[:status] == "canceled"
    @ach_transfers = @ach_transfers.search_recipient(params[:q]) if params[:q].present?

    @checks = @checks.in_transit_or_in_transit_and_processed if params[:status] == "in_transit"
    @checks = @checks.deposited if params[:status] == "deposited"
    @checks = @checks.canceled if params[:status] == "canceled"
    @checks = @checks.search_recipient(params[:q]) if params[:q].present?

    @increase_checks = @increase_checks.in_transit if params[:status] == "in_transit"
    @increase_checks = @increase_checks.deposited if params[:status] == "deposited"
    @increase_checks = @increase_checks.canceled if params[:status] == "canceled"
    @increase_checks = @increase_checks.search_recipient(params[:q]) if params[:q].present?

    @disbursements = @disbursements.reviewing_or_processing if params[:status] == "in_transit"
    @disbursements = @disbursements.fulfilled if params[:status] == "deposited"
    @disbursements = @disbursements.rejected if params[:status] == "canceled"
    @disbursements = @disbursements.search_name(params[:q]) if params[:q].present?

    @paypal_transfers = @paypal_transfers.approved.or(@paypal_transfers.pending) if params[:status] == "in_transit"
    @paypal_transfers = @paypal_transfers.deposited if params[:status] == "deposited"
    @paypal_transfers = @paypal_transfers.rejected if params[:status] == "canceled"
    @paypal_transfers = search_recipients(@paypal_transfers) if params[:q].present?

    @wires = @wires.approved.or(@wires.pending) if params[:status] == "in_transit"
    @wires = @wires.deposited if params[:status] == "deposited"
    @wires = @wires.rejected if params[:status] == "canceled"
    @wires = search_recipients(@wires) if params[:q].present?

    @wise_transfers = @wise_transfers.approved.or(@wise_transfers.pending).or(@wise_transfers.sent) if params[:status] == "in_transit"
    @wise_transfers = @wise_transfers.deposited if params[:status] == "deposited"
    @wise_transfers = @wise_transfers.rejected.or(@wise_transfers.failed) if params[:status] == "canceled"
    @wise_transfers = search_recipients(@wise_transfers) if params[:q].present?

    # Apply transfer type filter
    all_transfers = [@increase_checks, @checks, @ach_transfers, @disbursements, @paypal_transfers, @wires, @wise_transfers]

    case params[:transfer_type]
    when "ach"
      all_transfers = [@ach_transfers]
    when "mailed_check"
      all_transfers = [@increase_checks, @checks]
    when "wise_transfer"
      all_transfers = [@wise_transfers]
    when "wire_transfer"
      all_transfers = [@wires]
    when "hcb_transfer"
      all_transfers = [@disbursements]
    when "paypal"
      all_transfers = [@paypal_transfers]
    end

    @transfers = Kaminari.paginate_array(all_transfers.flatten.sort_by { |o| o.created_at }.reverse!).page(params[:page]).per(safe_per(100))
    preload_transfer_rows(@transfers.to_a)

    @filter_options = transfer_filter_options
    helpers.validate_filter_options(@filter_options, params)
    @has_filter = helpers.check_filters?(@filter_options, params)
  end

  def new_transfer
    authorize! @event
  end

  def promotions
    authorize! @event

    @active_teenagers_count = @event.users.active_teenager.count

    @perks_available = allowed_to?(:claim_manager_perks?, @event)
    @member_perks_available = allowed_to?(:claim_member_perks?, @event)

    # I'm so sorry, this is awful & temporary
    @is_argosy = @event.plan.is_a?(Event::Plan::Argosy2025) || @event.plan.is_a?(Event::Plan::Argosy2026)
  end

  def reimbursements
    authorize! @event
    @total = Reimbursement::Report.amount_cents_by_id(@event.reimbursement_reports.to_calculate_total.where(currency: "USD")).values.sum
    @total += Reimbursement::PayoutHolding.where(reimbursement_reports_id: @event.reimbursement_reports.reimbursed.where.not(currency: "USD")).sum(:amount_cents)
    @total += Money.from_cents(@event.reimbursement_reports.pending.where.not(currency: "USD").sum(&:cached_wise_transfer_quote_amount)).cents
    @reimbursed = Reimbursement::PayoutHolding.where(reimbursement_reports_id: @event.reimbursement_reports.reimbursed).sum(:amount_cents)
    @pending = @total - @reimbursed

    @format_reports_with_currency = @event.reimbursement_reports.where.not(currency: "USD").exists?

    @reports = @event.reimbursement_reports.visible
    @reports = @reports.draft if params[:status] == "draft"
    @reports = @reports.submitted if params[:status] == "review_required"
    @reports = @reports.reimbursement_requested if params[:status] == "pending"
    @reports = @reports.where(aasm_state: ["reimbursement_approved", "reimbursed"]) if params[:status] == "reimbursed"
    @reports = @reports.rejected if params[:status] == "rejected"
    @reports = @reports.search(params[:q]) if params[:q].present?
    @reports = @reports.where("reimbursement_reports.created_at <= ?", params[:created_before]) if params[:created_before].present?
    @reports = @reports.where("reimbursement_reports.created_at >= ?", params[:created_after]) if params[:created_after].present?
    @reports = @reports.includes(:event, :payout_holding, user: { profile_picture_attachment: :blob }).order(created_at: :desc).page(params[:page] || 1).per(safe_per(25))
    @amounts = Reimbursement::Report.amount_cents_by_id(Reimbursement::Report.where(id: @reports.map(&:id)))

    @filter_options = [
      { key: "status", label: "Status", type: "select", options: %w[draft review_required pending reimbursed rejected] },
      { key_base: "created", label: "Date created", type: "date_range" }
    ]
    @has_filter = helpers.check_filters?(@filter_options, params)
  end

  def reimbursements_pending_review_icon
    authorize! @event
    @reimbursements_pending_review_count = @event.reimbursement_reports.submitted.count

    render :reimbursements_pending_review_icon, layout: false
  end

  def contractors_pending_review_icon
    authorize! @event
    # Only reviewers see a count; the badge is hidden (count 0) for everyone else.
    @contractors_pending_review_count = allowed_to?(:review?, @event, with: Payroll::PositionPolicy) ? @event.payroll_invoices.submitted.count : 0

    render :contractors_pending_review_icon, layout: false
  end

  def employees
    authorize! @event
    @employees = @event.employees.includes(:entity).order(
      Arel.sql("aasm_state = 'onboarded' DESC"),
      Arel.sql("aasm_state = 'onboarding' DESC"),
      "employees.created_at desc"
    )
    @employees = @employees.onboarding if params[:filter] == "onboarding"
    @employees = @employees.terminated if params[:filter] == "terminated"
    @employees = @employees.search(params[:q]) if params[:q].present?
    @earned_cents_by_employee = Employee::Payment.where(employee: @employees, aasm_state: %w[paid approved]).group(:employee_id).sum(:amount_cents)
    @pending_payments = @event.employee_payments.submitted.includes(reviewed_by: { profile_picture_attachment: :blob }, employee: [:event, { entity: { profile_picture_attachment: :blob } }], receipt: { file_attachment: :blob }).order(created_at: :desc)
  end

  def contractors
    authorize! @event

    @contractors = @event.payroll_positions.includes(:event, payee: :payments).order(created_at: :desc)

    can_review = allowed_to?(:review?, @event, with: Payroll::PositionPolicy)
    @pending_invoice_counts = can_review ? @event.payroll_invoices.submitted.group(:payroll_position_id).count : {}

    counts_by_status = @contractors.to_a.group_by(&:status).transform_values(&:count)
    @stats = {
      active: counts_by_status[:active] || 0,
      onboarding: counts_by_status[:onboarding] || 0,
      completed: counts_by_status[:completed] || 0,
    }

    if params[:q].present?
      # Contractors' emails are only rendered behind `contractor_details?`, so
      # only those viewers may match on them.
      @contractors = if allowed_to?(:contractor_details?, @event)
                       @contractors.search_recipient(params[:q])
                     else
                       @contractors.public_search_recipient(params[:q])
                     end
    end

    @table_columns = CONTRACTOR_COLUMNS.select { |c| !c[:details] || allowed_to?(:contractor_details?, @event) }
    @contractors = sorted_contractors(@contractors.to_a, @table_columns)
  end

  def sub_organizations
    authorize! @event

    respond_to do |format|
      format.html do
        cookies[:sub_organizations_view] = params[:view] if params[:view]
        @view = cookies[:sub_organizations_view] || "list"
        @sub_organization_count = visible_subevent_ids.size

        if @view == "list"
          @search = params[:q].presence
          @has_filter = @search.present?
          @rows = sub_organization_table_rows(search: @search)
        else
          sub_organizations = filtered_sub_organizations
          @sub_organizations = sub_organizations.not_hidden.page(params[:page]).per(safe_per(24))
          @hidden_sub_organizations = sub_organizations.hidden.to_a
          @active_card_counts = StaticPageService::Index.new(current_user:).active_card_counts(@sub_organizations.to_a + @hidden_sub_organizations)
        end
      end

      # CSV export intentionally does not consider filters
      format.csv do
        csv = CSV.generate(headers: true) do |csv|
          # We include the public ID because our partners iterate this CSV to
          # access organizations via the V3 API. The public ID serves has a
          # robust, immutable identifier compared to slugs.
          # Rows cover the whole subtree, not just direct sub-organizations, so
          # the parent ID is what lets consumers rebuild the tree. Rows for the
          # top level point at this organization, which has no row of its own.
          csv << ["ID", "Name", "Slug", "Balance", "Tags", "Parent ID"]

          Event.where(id: visible_descendant_ids).includes(:ledger, :scoped_tags, :parent).find_each do |e|
            tags_for_parent = e.scoped_tags.select { |tag| tag.parent_event_id == e.parent_id }
            csv << [e.public_id, e.name, e.slug, e.balance_v2_cents / 100.0, tags_for_parent.map(&:name).join(", "), e.parent&.public_id].map { |value| SafeCsv.sanitize(value) }
          end
        end

        send_data csv, filename: "#{@event.name}'s sub-organizations.csv", type: "text/csv", disposition: :attachment
      end

      # Like the CSV, the XLSX export intentionally does not consider filters.
      # Unlike the CSV, it includes every visible descendant (not just direct
      # sub-organizations), rendered as a collapsible tree via row grouping.
      format.xlsx do
        send_data(
          Event::SubOrganizationsExport.new(@event, descendant_ids: visible_descendant_ids).xlsx,
          filename: "#{@event.name}'s sub-organizations.xlsx",
          type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
          disposition: :attachment
        )
      end
    end

  end

  def async_sub_organization_rows
    authorize! @event

    @rows = sub_organization_table_rows
    @guides = tree_guides

    render :sub_organization_rows, layout: false
  end

  def create_sub_organization
    authorize! @event

    if params[:email].blank?
      flash[:error] = "Organizer email is required"
      return redirect_back fallback_location: event_sub_organizations_path(@event)
    end

    # Use the current user as POC if they're an admin, otherwise use the system user (bank@hackclub.com)
    poc_id = current_user.admin? ? current_user.id : User.system_user.id

    subevent = ::EventService::Create.new(
      name: params[:name],
      emails: [params[:email]],
      cosigner_email: params[:cosigner_email],
      is_signee: true,
      country: params[:country],
      point_of_contact_id: poc_id,
      invited_by: current_user,
      is_public: @event.is_public,
      plan: @event.config.subevent_plan.presence,
      risk_level: @event.risk_level,
      parent_event: @event,
      scoped_tags: params[:scoped_tags],
      contract_extra_prefills: {
        "grant_amount_cents": @event.config.subevent_plan == "Event::Plan::Argosy2026" ? params[:argosy_grant_amount].to_i : nil
      }.compact
    ).run

    redirect_to subevent
  end

  def check_sub_organization_name
    authorize! @event, to: :create_sub_organization?

    name = params[:name].to_s.strip

    if name.blank?
      return render json: { duplicate: false }
    end

    duplicate = @event.descendants.find_by("lower(name) = ?", name.downcase)

    if duplicate
      render json: {
        duplicate: true,
        org_name: duplicate.name,
        org_url: event_path(duplicate)
      }
    else
      render json: { duplicate: false }
    end
  end

  def toggle_hidden
    authorize! @event

    if @event.hidden?
      flash[:success] = "Event un-hidden"
      @event.update(hidden_at: nil)
    else
      @event.update(hidden_at: Time.now)
      file_redirects = [
        "https://cdn.hackclub.com/019c2570-f1b0-7b5e-957e-8b05a76344fd/barking_dog_turned_into_wood_meme.mp4",
        "https://cdn.hackclub.com/019c2570-f243-7802-a276-f4f6c35b67a8/dog_transforms_after_seeing_chair.mp4",
        "https://cdn.hackclub.com/019c2570-f3c5-7fff-9824-12d7eb6089fc/dog_turns_into_bread__but_it_s_in_hd.mp4",
        "https://cdn.hackclub.com/019c2570-f36c-7ea4-a7e1-4a251c8d39e9/run_now_meme.mp4",
        "https://cdn.hackclub.com/019c2570-da59-7be2-9275-100f44b60ac9/bonk_sound_effect.mp4",
        "https://cdn.hackclub.com/019c2570-e103-73f6-8f6d-c97881b8904e/disappearing_doge_meme.mp4"
      ].sample

      redirect_to file_redirects, allow_other_host: true
    end
  end

  def remove_header_image
    authorize! @event

    @event.donation_header_image.purge_later

    redirect_back fallback_location: edit_event_path(@event)
  end

  def remove_background_image
    authorize! @event

    @event.background_image.purge_later

    redirect_back fallback_location: edit_event_path(@event)
  end

  def remove_logo
    authorize! @event

    @event.logo.purge_later

    redirect_back fallback_location: edit_event_path(@event)
  end

  def toggle_event_tag
    @event_tag = EventTag.find(params[:event_tag_id])

    authorize! @event
    authorize! @event_tag

    if @event.event_tags.where(id: @event_tag.id).exists?
      @event.event_tags.destroy(@event_tag)
    else
      @event.event_tags << @event_tag
    end

    redirect_back fallback_location: edit_event_path(@event, tab: "admin")
  end

  def audit_log
    authorize! @event
  end

  def statements
    authorize! @event

    @start_date = (@event.activated_at || @event.created_at).beginning_of_month.to_date
    @end_date = Date.today.prev_month.beginning_of_month.to_date
  end

  def statement_of_activity
    authorize! @event

    start_date = params[:start]
    # All time can be too many rows for one page, so the page defaults to the last 12 months.
    if !request.format.xlsx? && params[:start].blank? && params[:end].blank? && params[:all_time].blank?
      start_date = [12.months.ago.to_date + 1.day, (@event.activated_at || @event.created_at).to_date].max
    end

    @statement_of_activity = Event::StatementOfActivity.new(
      @event,
      start_date_param: start_date,
      end_date_param: params[:end],
      include_descendants: ActiveRecord::Type::Boolean.new.cast(params[:include_descendants] || true),
    )

    respond_to do |format|
      format.html
      format.xlsx do
        send_data(
          @statement_of_activity.xlsx,
          filename: "#{@event.name} - Statement of Activity.xlsx",
          type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
          disposition: "attachment"
        )
      end
    end
  end

  def termination
    authorize! @event

    @successor = params[:successor] || "The Hack Foundation"

    @start = params[:start]&.to_datetime || @event.activated_at || @event.created_at

    @end = params[:end]&.to_datetime || Time.now

    respond_to do |format|
      format.html do
        redirect_to @event
      end
      format.pdf do
        render_pdf "Termination Letter for #{@event.name}"
      end
    end
  end

  def validate_slug
    authorize! @event

    if params[:value].blank? || params[:value] == @event.slug
      render json: { valid: true }
    elsif @event.tap { |e| e.slug = params[:value] }.valid?
      render json: { valid: true, hint: "This URL is available!" }
    else
      render json: { valid: false, hint: "This URL is unavailable." }
    end
  end

  def activation_flow
    authorize! @event
  end

  def activate
    authorize! @event

    params[:event][:files]&.each do |file|
      Document.create(user: current_user, event_id: @event.id, name: file.original_filename, file:)
    end

    if event_params[:plan] && event_params[:plan] != @event.plan.type
      @event.plan.mark_inactive!(event_params[:plan]) # deactivate old plan and replace it
    end

    if @event.update(event_params.except(:files, :plan).merge({ demo_mode: false }))
      flash[:success] = "Organization successfully activated."
      redirect_to event_path(@event)
      @event.set_airtable_status("Onboarded")
    else
      render :activation_flow, status: :unprocessable_content
    end
  end

  def claim_point_of_contact
    authorize! @event

    if @event.update(point_of_contact: current_user)
      flash[:success] = "You're now the point of contact for #{@event.name}."
    else
      flash[:error] = "Failed to assign you as point of contact."
    end

    redirect_back fallback_location: edit_event_path(@event.slug)
  end

  def self.filter_transaction_type(type, settled_transactions:, pending_transactions:)
    # Be careful! This is used by the v4 API so beware of breaking changes.
    type_filters = {
      "ach_transfer"           => {
        "settled" => ->(t) { t.local_hcb_code.ach_transfer? },
        "pending" => ->(t) { t.raw_pending_outgoing_ach_transaction_id }
      },
      "mailed_check"           => {
        "settled" => ->(t) { t.local_hcb_code.check? || t.local_hcb_code.increase_check? },
        "pending" => ->(t) { t.raw_pending_outgoing_check_transaction_id || t.increase_check_id }
      },
      "hcb_transfer"           => {
        "settled" => ->(t) { t.local_hcb_code.outgoing_disbursement&.inter_event_transfer? || t.local_hcb_code.incoming_disbursement&.inter_event_transfer? },
        "pending" => ->(t) { t.local_hcb_code.outgoing_disbursement&.inter_event_transfer? || t.local_hcb_code.incoming_disbursement&.inter_event_transfer? }
      },
      "card_charge"            => {
        "settled" => ->(t) { t.raw_stripe_transaction },
        "pending" => ->(t) { t.raw_pending_stripe_transaction_id }
      },
      "check_deposit"          => {
        "settled" => ->(t) { t.local_hcb_code.check_deposit? },
        "pending" => ->(t) { t.check_deposit_id }
      },
      "donation"               => {
        "settled" => ->(t) { t.local_hcb_code.donation? },
        "pending" => ->(t) { t.raw_pending_donation_transaction_id }
      },
      "invoice"                => {
        "settled" => ->(t) { t.local_hcb_code.invoice? },
        "pending" => ->(t) { t.raw_pending_invoice_transaction_id }
      },
      "refund"                 => {
        "settled" => ->(t) { t.local_hcb_code.stripe_refund? },
        "pending" => ->(t) { false }
      },
      "fiscal_sponsorship_fee" => {
        "settled" => ->(t) { t.local_hcb_code.fee_revenue? || t.fee_payment? },
        "pending" => ->(t) { t.raw_pending_bank_fee_transaction_id }
      },
      "reimbursement"          => {
        "settled" => ->(t) { t.local_hcb_code.reimbursement_expense_payout? },
        "pending" => ->(t) { false }
      },
      "wire"                   => {
        "settled" => ->(t) { t.local_hcb_code.wire? },
        "pending" => ->(t) { t.wire_id }
      },
      "paypal_transfer"        => {
        "settled" => ->(t) { t.local_hcb_code.paypal_transfer? },
        "pending" => ->(t) { t.paypal_transfer_id }
      },
      "wise_transfer"          => {
        "settled" => ->(t) { t.local_hcb_code.wise_transfer? },
        "pending" => ->(t) { t.wise_transfer_id }
      }
    }

    if type
      filter = type_filters[type]
      if filter
        settled_transactions = settled_transactions.select(&filter["settled"])
        pending_transactions = pending_transactions.select(&filter["pending"])
      end
    end

    { settled_transactions:, pending_transactions: }
  end

  def merchants_filter
    authorize! @event

    @merchant = params[:merchant]

    # Cached rather than grouping the ledger's card charges on every page
    # that shows the filter menu, since its Merchant tab loads with the page.
    @merchants = Rails.cache.fetch("merchants_filter_#{@event.id}", expires_in: 5.minutes) { @event.merchants(limit: 30) }
    expires_in 5.minutes
  end

  def users_filter
    @use_card_grant_ledgers = params[:card_grants].present?
    authorize! @event, to: @use_card_grant_ledgers ? :card_grant_overview? : :ledger?
    return head :not_found unless signed_in?

    set_ledger_filters
    expires_in 5.minutes
  end

  def request_call
    authorize! @event

    EventMailer.with(event: @event, requesting_user: current_user).ops_call_requested.deliver_later
    EventMailer.with(event: @event, user: current_user).user_call_requested.deliver_later
    @event.config.update!(hide_onboarding_message: true)

    flash[:success] = "A member of our team will reach out to schedule a call soon!"
    redirect_to event_path(@event)
  end

  def hide_onboarding_message
    authorize! @event

    @event.config.update!(hide_onboarding_message: true)

    redirect_to event_path(@event)
  end

  def ledger
    authorize! @event
    @per = safe_per(100)

    @items = ledger_query.execute(ledgers: @ledgers)
                         .page(params[:page]).per(@per)

    # Unlike the old transactions page, every filter is safe here: the running
    # balance is computed over the whole ledger, not the filtered page.
    @show_running_balance = allowed_to?(:view_running_balances?, @event) && current_user.running_balance_enabled?
    @running_balances = Ledger::Query.running_balance_cents(items: @items, ledgers: @ledgers) if @show_running_balance
  rescue Authz::NotAuthorized
    return head :not_found
  end

  private

  # Settings that change who can see the money or how it moves. Changing any of
  # them in `#update` logs an `event.update` activity.
  TRACKED_SETTINGS = %w[name slug is_public financially_frozen donation_page_enabled reimbursements_require_organizer_peer_review].freeze
  TRACKED_CARD_GRANT_LOCKS = %w[merchant_lock category_lock keyword_lock].freeze
  private_constant :TRACKED_SETTINGS, :TRACKED_CARD_GRANT_LOCKS

  def tracked_settings_changes
    changes = @event.saved_changes.slice(*TRACKED_SETTINGS).to_h # YAML can only store a plain Hash

    # The lock lists can be long, so the activity only says they changed
    lock_changes = (@event.card_grant_setting&.saved_changes || {}).slice(*TRACKED_CARD_GRANT_LOCKS)
    lock_changes.each do |field, (before, after)|
      changes[field] = "changed" unless before.presence == after.presence
    end

    changes
  end

  def record_settings_activity(changes, via_plan: false)
    return if changes.empty?

    Rails.error.handle do
      @event.create_activity(
        key: "event.update",
        owner: current_user,
        event_id: @event.id,
        parameters: { changes:, via_plan: (true if via_plan) }.compact
      )
    end
  end

  # The admin tab is only for auditors, and the donations, reimbursements and
  # card grants tabs only exist once the organization is approved and its plan
  # allows them (the settings nav applies the same rules). `edit.html.erb` also
  # calls this, so it falls back to the details form if it's ever handed an
  # unavailable tab.
  def settings_tab_available?(tab)
    case tab
    when "donations" then @event.approved? && @event.plan.donations_enabled?
    when "reimbursements" then @event.approved? && @event.plan.reimbursements_enabled?
    when "card_grants" then @event.approved? && @event.plan.card_grants_enabled?
    when "admin" then allowed_to?(:view_admin_settings?, @event)
    else SETTINGS_TABS.include?(tab)
    end
  end

  def prepare_settings_tab(tab)
    @settings_tab = tab
    @frame = params[:frame]
    @activities_before = params[:activities_before] || Time.now
    @activities = PublicActivity::Activity.for_event(@event).before(@activities_before).order(created_at: :desc).preloaded_for_feed.page(params[:page]).per(25) if @settings_tab == "audit_log"

    CardGrantSetting.find_or_create_by!(event: @event) if @settings_tab == "card_grants"
  end

  def process_hidden_param!(params_hash)
    if params_hash[:hidden] == "1" && !@event.hidden_at.present?
      params_hash[:hidden_at] = Time.current
    elsif params_hash[:hidden] == "0" && @event.hidden_at.present?
      params_hash[:hidden_at] = nil
    end
    params_hash.delete(:hidden)
  end

  def tree_guides
    guides = params[:guides].to_s

    guides.match?(TREE_GUIDES) ? guides : ""
  end

  # Memoized across the several surfaces of this page that need it.
  def visible_descendant_ids
    @visible_descendant_ids ||= @event.visible_descendant_ids(current_user)
  end

  def visible_subevent_ids
    children = Rails.cache.fetch("sub_organization_children_#{@event.id}", expires_in: 5.minutes) do
      @event.subevents.pluck(:id, :is_public, :hidden_at)
    end

    return children.map(&:first) if @event.sees_all_descendants?(current_user)

    organized_ids = @event.reader_event_ids(current_user)
    children.filter_map { |id, is_public, hidden_at| id if (is_public && hidden_at.nil?) || organized_ids.include?(id) }
  end

  # Each event's available balance on its primary ledger, keyed by event id.
  # Reading the ids back through Event drops soft-deleted ones.
  def sub_organization_ledger_balances(event_ids)
    Event.where(id: event_ids.uniq).includes(:ledger, :plan).to_h { |event| [event.id, event.ledger.available_balance_cents] }
  end

  # Every id beneath `id` in `children` (a parent id => child ids map).
  def subtree_ids(id, children)
    children.fetch(id, []).flat_map { |child_id| [child_id, *subtree_ids(child_id, children)] }
  end

  def sub_organization_table_rows(search: nil)
    scope =
      if search
        Event.where(id: visible_descendant_ids)
             .where("name ILIKE ?", "%#{Event.sanitize_sql_like(search)}%")
      else
        Event.where(id: visible_subevent_ids)
      end

    events = scope.includes(:parent, :scoped_tags, logo_attachment: :blob)
                  .reorder(:name, :id)
                  .to_a

    expandable = search ? Set.new : @event.expandable_subevent_ids(current_user)
    organizer_counts = OrganizerPosition.where(event: events).group(:event_id).count

    events.map do |event|
      {
        event:,
        expandable: expandable.include?(event.id),
        organizer_count: organizer_counts[event.id] || 0,
        parent: (event.parent unless event.parent_id == @event.id)
      }
    end
  end

  def filtered_sub_organizations
    search = params[:q] || params[:search]
    scoped_tag = Event::ScopedTag.find_by(name: params[:tag])

    relation = @event.subevents.where(id: visible_descendant_ids).includes(:scoped_tags, :parent, logo_attachment: :blob, background_image_attachment: :blob, organizer_positions: :user)
    relation = relation.where("name ILIKE ?", "%#{search}%") if search.present?
    relation = relation.where(id: Event::ScopedTagsEvent.where(event_scoped_tag_id: scoped_tag.id).select(:event_id)) if scoped_tag.present?
    relation = relation.order(created_at: :desc)

    @filter_options = [
      { key: "tag", label: "Tag", type: "select", options: @event.subevent_scoped_tags.map(&:name) }
    ]
    @has_filter = helpers.check_filters?(@filter_options, params)

    relation
  end

  # Only allow a trusted parameter "white list" through.
  def event_params
    permitted_params = [
      :name,
      :short_name,
      :description,
      :start,
      :end,
      :address,
      :emburse_department_id,
      :country,
      :postal_code,
      :risk_level,
      :point_of_contact_id,
      :slug,
      :hidden,
      :show_top_donors,
      :show_recent_donors,
      :donation_page_enabled,
      :donation_page_message,
      :donation_tiers_enabled,
      :reimbursements_require_organizer_peer_review,
      :reimbursement_reviewer_selection,
      :public_reimbursement_page_enabled,
      :public_reimbursement_page_message,
      :donation_thank_you_message,
      :donation_reply_to_email,
      :is_public,
      :is_indexable,
      :holiday_features,
      :public_message,
      :donation_header_image,
      :donation_header_image_focal_x,
      :donation_header_image_focal_y,
      :donation_header_image_zoom,
      :logo,
      :website,
      :background_image,
      :stripe_card_logo,
      :stripe_card_shipping_type,
      :plan,
      :financially_frozen,
      {
        card_grant_setting_attributes: [
          :merchant_lock,
          :category_lock,
          :keyword_lock,
          :invite_message,
          :banned_merchants,
          :banned_categories,
          :expiration_preference,
          :reimbursement_conversions_enabled,
          :pre_authorization_required,
          :block_suspected_fraud,
          :support_message,
          :support_url
        ],
        config_attributes: [
          :id,
          :anonymous_donations,
          :cover_donation_fees,
          :donation_redirect_url,
          :contact_email,
          :generate_monthly_announcement,
          :subevent_plan,
          :subevent_name_prefix
        ]
      }
    ]

    # Reparenting is deliberately gated on a per-user flag on top of the admin
    # check: moving an organization under a different parent is rarely needed
    # and easy to get wrong, so it is kept out of reach of most admins. The
    # flag is not a rollout; don't remove it just because it has been around.
    if Flipper.enabled?(:parent_event_assignment_2025_09_18, current_user)
      permitted_params << :parent_id
    end

    result_params = params.require(:event).permit(*permitted_params)

    # convert whatever the user inputted into something that is a legal slug
    result_params[:slug] = ActiveSupport::Inflector.parameterize(user_event_params[:slug]) if result_params[:slug]

    result_params
  end

  def allowed_plan_class(plan_type)
    return nil unless plan_type.is_a?(String)

    Plan.descendants.find { |plan_class| plan_class.name == plan_type }
  end

  def allowed_plan_type?(plan_type)
    allowed_plan_class(plan_type).present?
  end

  def user_event_params
    result_params = params.require(:event).permit(
      :short_name,
      :description,
      :address,
      :slug,
      :hidden,
      :start,
      :end,
      :show_top_donors,
      :show_recent_donors,
      :donation_page_enabled,
      :donation_page_message,
      :donation_tiers_enabled,
      :reimbursements_require_organizer_peer_review,
      :reimbursement_reviewer_selection,
      :public_reimbursement_page_enabled,
      :public_reimbursement_page_message,
      :donation_thank_you_message,
      :donation_reply_to_email,
      :is_public,
      :is_indexable,
      :holiday_features,
      :public_message,
      :donation_header_image,
      :donation_header_image_focal_x,
      :donation_header_image_focal_y,
      :donation_header_image_zoom,
      :logo,
      :website,
      :background_image,
      :stripe_card_logo,
      card_grant_setting_attributes: [
        :merchant_lock,
        :category_lock,
        :keyword_lock,
        :invite_message,
        :banned_merchants,
        :banned_categories,
        :expiration_preference,
        :reimbursement_conversions_enabled,
        :pre_authorization_required,
        :block_suspected_fraud,
        :support_message,
        :support_url
      ],
      config_attributes: [
        :id,
        :anonymous_donations,
        :cover_donation_fees,
        :donation_redirect_url,
        :contact_email,
        :generate_monthly_announcement
      ]
    )

    # convert whatever the user inputted into something that is a legal slug
    result_params[:slug] = ActiveSupport::Inflector.parameterize(result_params[:slug]) if result_params[:slug]

    result_params
  end

  def set_transaction_filters
    # The search query name was historically `search`. It has since been renamed
    # to `q`. This following line retains backwards compatibility.
    params[:q] ||= params[:search]

    reject_disabled_filters
    return if performed?

    if params[:tag]
      @tag = Tag.find_by(event_id: @event.id, label: params[:tag])
    end

    @user = @event.users.friendly.find(params[:user], allow_nil: true) if params[:user]

    @type = params[:type].presence
    @start_date = filter_date_param(:start)
    @end_date = filter_date_param(:end)
    @minimum_amount = params[:minimum_amount].presence ? Money.from_amount(params[:minimum_amount].to_f) : nil
    @maximum_amount = params[:maximum_amount].presence ? Money.from_amount(params[:maximum_amount].to_f) : nil
    @missing_receipts = params[:missing_receipts].present?
    @merchant = params[:merchant].presence
    @direction = params[:direction].presence
    @category = TransactionCategory.find_by(slug: params[:category])
    @subledger = params[:subledger].presence

    # Also used in Transactions page UI (outside of Ledger)
    if @subledger
      @users = User.where(id: @event.card_grants.select(:user_id)).with_attached_profile_picture.order(Arel.sql("CONCAT(preferred_name, full_name) ASC"))
    else
      @users = @event.users.with_attached_profile_picture.order(Arel.sql("CONCAT(preferred_name, full_name) ASC"))
    end

    @merchant_name = @event.merchant_name(@merchant) || "Merchant #{@merchant}" if @merchant
  end

  def _show_pending_transactions
    return [] if params[:page] && params[:page] != "1"
    return [] if params[:direction]

    pending_transactions = PendingTransactionEngine::PendingTransaction::All.new(
      event_id: @event.id,
      search: params[:q],
      tag_id: @tag&.id,
      minimum_amount: @minimum_amount,
      maximum_amount: @maximum_amount,
      revenue: @direction == "revenue",
      expenses: @direction == "expenses",
      user: @user,
      start_date: @start_date,
      end_date: @end_date,
      missing_receipts: @missing_receipts,
      category: @category,
      merchant: @merchant,
      order_by: @order_by&.to_sym || "date",
      subledger: @subledger
    ).run
    PendingTransactionEngine::PendingTransaction::AssociationPreloader.new(pending_transactions:, event: @event).run!
    pending_transactions
  end

  def set_cacheable
    has_filters = !(
      params[:q].blank? &&
        params[:page].blank? &&
        params[:per].blank? &&
        @user.nil? &&
        @tag.blank? &&
        @type.blank? &&
        @start_date.blank? &&
        @end_date.blank? &&
        @minimum_amount.nil? &&
        @maximum_amount.nil? &&
        @direction.nil? &&
        @category.nil? &&
        @merchant.nil? &&
        !@missing_receipts
    )

    @cacheable = !(allowed_to?(:view_team_ledger?, @event) || has_filters)
  end

  def set_timeframe
    @start_date, @end_date = BreakdownEngine.date_range(params[:timeframe])
  end

  def set_event_follow
    @event_follow = Event::Follow.where({ user_id: current_user.id, event_id: @event.id }).first if current_user
  end

  # Rate and total paid are only shown (and sortable) for viewers allowed to see
  # contractor details.
  CONTRACTOR_COLUMNS = [
    { key: "status", sort_by: ->(c) { c.status_text.to_s.downcase } },
    { key: "name", sort_by: ->(c) { c.payee.display_name.to_s.downcase } },
    { key: "period", sort_by: ->(c) { [c.start_date, c.end_date] } },
    { key: "rate", details: true, sort_by: ->(c) { c.rate_cents } },
    { key: "purpose", sort_by: ->(c) { c.description.to_s.downcase } },
    { key: "total_paid", display: "Total paid", right: true, details: true, sort_by: ->(c) { c.payee.total_paid_cents } },
  ].freeze
  private_constant :CONTRACTOR_COLUMNS

  # Status and total paid are computed in Ruby, so contractors are sorted in
  # memory. Without a sort param they stay newest first.
  def sorted_contractors(contractors, columns)
    column = columns.find { |c| c[:key] == params[:sort] } if allowed_to?(:contractor_details?, @event)
    return contractors unless column

    sorted = contractors.sort_by { |c| [column[:sort_by].call(c), c.created_at] }
    params[:direction] == "asc" ? sorted : sorted.reverse
  end

  # Recipients' email addresses on the transfers and payments pages are only
  # ever shown to organizers, so a search that matched on them would confirm,
  # to anyone who can view a public organization, that a given address was
  # paid. Everyone else only searches the recipient's name.
  def search_recipients(relation)
    if allowed_to?(:search_recipient_emails?, @event)
      relation.search_recipient(params[:q])
    else
      relation.public_search_recipient(params[:q])
    end
  end

  def preload_transfer_rows(records)
    ActiveRecord::Associations::Preloader.new(records:, associations: { ledger_item: { primary_ledger: :event } }).call
  end

  def wire_cents_by_state(wires)
    amounts = Wire.usd_amount_cents_by_id(wires)
    cents = Hash.new(0)
    wires.each { |wire| cents[wire.aasm_state] += amounts[wire.id].to_i }
    cents
  end

  def transfer_filter_options
    transfer_types = []
    transfer_types << "ach" if @event.ach_transfers.exists?
    transfer_types << "mailed_check" if @event.checks.exists? || @event.increase_checks.exists?
    transfer_types << "wise_transfer" if @event.wise_transfers.exists?
    transfer_types << "wire_transfer" if @event.wires.exists?
    transfer_types << "hcb_transfer" if @event.outgoing_disbursements.not_card_grant_related.exists?
    transfer_types << "paypal" if @event.paypal_transfers.exists?

    transfer_type_display = {
      "ach"           => "ACH",
      "mailed_check"  => "Mailed check",
      "wise_transfer" => "Wise transfer",
      "wire_transfer" => "Wire transfer",
      "hcb_transfer"  => "HCB transfer",
      "paypal"        => "PayPal"
    }

    [
      { key: "status", label: "Status", type: "select", options: %w[deposited in_transit canceled] },
      { key: "transfer_type", label: "Type", type: "select", options: transfer_types.map { |t| [transfer_type_display[t], t] } }
    ]
  end

  def serialize_event(event, member:)
    {
      name: event.name,
      slug: event.slug,
      logo: event.logo.attached? ? Rails.application.routes.url_helpers.url_for(event.logo) : "none",
      demo_mode: event.demo_mode,
      member:,
      features: {
        subevents: event.subevents_enabled?,
        card_grants: event.plan.card_grants_enabled?
      }
    }
  end

end
