# frozen_string_literal: true

class AdminController < Admin::BaseController
  include Admin::PaymentApprovable
  include Admin::TransferApprovable
  include Admin::ReviewRedirect
  include ComboboxSearchable

  RECENT_ACTIVITY_LIMIT = 3
  HOMEPAGE_LIST_LIMIT = 5
  FEE_REVENUE_HISTORY_LIMIT = 12
  # What a task count reports when its service can't be reached: invalidly
  # high, so the ops team notices and reports it.
  TASK_SIZE_UNAVAILABLE = 9999

  WISE_MAPPING_ERRORS = [ArgumentError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound].freeze

  before_action :require_admin, only: [:set_wise_transfer, :set_wise_transfer_return]

  def index
    # /admin used to redirect here; keep that for admins without the redesign.
    return redirect_to events_admin_index_path unless admin_sidebar_layout?

    totals = CanonicalTransactionService::Stats::DailyTotals.new(days: 30).run
    @raised_series = totals[:raised]
    @spent_series = totals[:spent]

    @raised_total = @raised_series.sum { |point| point[:value] }
    @spent_total = @spent_series.sum { |point| point[:value] }

    # All-time volume, as the old admin tools page showed. Cached since it sums
    # the whole table.
    @transaction_volume = Rails.cache.fetch("admin/index/transaction_volume", expires_in: 1.hour) do
      CanonicalTransaction.included_in_stats.sum("abs(amount_cents)")
    end

    # What the next weekly charge collects: each organization's fee balance, as
    # `BankFeeService::Create` charges it, and how many organizations owe one.
    @upcoming_fees = Rails.cache.fetch("admin/index/upcoming_fees", expires_in: 10.minutes) do
      balances = Event.where(id: Event.event_ids_with_pending_fees.map { |row| row["event_id"] }).find_each.map(&:fee_balance_v2_cents)
      { amount_cents: balances.sum, events_count: balances.count(&:positive?) }
    end
    @next_fee_charge_on = Date.current.next_occurring(:monday)
    # The latest weekly collections, oldest first, for the card's trend.
    @fee_revenue_history = FeeRevenue.where.not(amount_cents: nil).order(id: :desc).limit(FEE_REVENUE_HISTORY_LIMIT).to_a.reverse

    # Ordered by id rather than created_at, which isn't indexed on this table.
    # Fetches more than the card shows, so activities whose record is gone
    # don't leave it short.
    recent = PublicActivity::Activity.all.order(id: :desc).preloaded_for_feed.first(RECENT_ACTIVITY_LIMIT * 4)
    @activities = helpers.renderable_activities(recent).first(RECENT_ACTIVITY_LIMIT)

    # The latest money in and out across HCB, as the sparklines count it.
    recent_transactions = CanonicalTransaction.included_in_stats.includes(:local_hcb_code).order(date: :desc, id: :desc).limit(HOMEPAGE_LIST_LIMIT)
    @recent_revenue = recent_transactions.revenue.to_a
    @recent_expenses = recent_transactions.expense.to_a

    # Recently active users, from their own (not impersonated) sessions. Reads
    # more sessions than it shows, as one user often has several.
    sessions = User::Session.not_impersonated.where.not(last_seen_at: nil).order(last_seen_at: :desc).limit(HOMEPAGE_LIST_LIMIT * 10).pluck(:user_id, :last_seen_at)
    last_seen = sessions.uniq(&:first).first(HOMEPAGE_LIST_LIMIT).to_h
    users = User.where(id: last_seen.keys).index_by(&:id)
    @recently_active_users = last_seen.filter_map { |user_id, seen_at| [users[user_id], seen_at] if users[user_id] }
  end

  # The sidebar links and admin tools pinned to the homepage, in the order
  # they were pinned. Pins live in the browser's localStorage, so the page asks
  # for them by id.
  def pinned_cards
    return head(:not_found) unless admin_sidebar_layout?

    @cards = helpers.admin_pinned_cards(Array(params[:ids]))

    render :pinned_cards, layout: false
  end

  def nav
    nav_class = admin_sidebar_layout? ? Admin::SidebarNav : Admin::Nav
    @nav = nav_class.new(page_title: params[:title])

    render :nav, layout: false
  end

  def task_size
    starting = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    size = pending_task params[:task_name].to_sym
    ending = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    elapsed = ending - starting

    respond_to do |format|
      format.json { render json: { elapsed:, size: } }
      format.html do
        badge = if admin_sidebar_layout? && size == TASK_SIZE_UNAVAILABLE
                  # The redesign says so rather than showing the sentinel count.
                  helpers.tag.span "?", class: "badge bg-muted h-fit tooltipped tooltipped--w", "aria-label": "Couldn't load this count"
                else
                  helpers.badge_for size, class: "bg-#{size == 0 ? "muted" : "accent"}"
                end

        render html: helpers.turbo_frame_tag(params[:task_name]) { badge }
      end
    end
  end

  def negative_events
    @negative_events = Event.negatives
  end

  def transaction
    @canonical_transaction = CanonicalTransaction.find(params[:id])
    @hcb_code = @canonical_transaction.local_hcb_code

    # potentials
    @potential_donation_payouts = DonationPayout.donation_hcb_code.where(amount: @canonical_transaction.amount_cents)
    @potential_invoice_payouts = InvoicePayout.invoice_hcb_code.where(amount: @canonical_transaction.amount_cents)

    # other
    @canonical_pending_transactions = CanonicalPendingTransaction.unmapped.where(amount_cents: @canonical_transaction.amount_cents)
    @ahoy_events = Ahoy::Event.where("name in (?) and (properties->'canonical_transaction'->>'id')::int = ?", [::SystemEventService::Write::SettledTransactionMapped::NAME, ::SystemEventService::Write::SettledTransactionCreated::NAME], @canonical_transaction.id).order("time desc")
    @sent_wise_transfers = WiseTransfer.sent # for the Wise transfer mapping dropdown

    if @canonical_transaction.amount_cents.negative? && WiseTransfer.wise_ach?(@canonical_transaction)
      potential_wise_transfers = WiseTransfer.sent.where(usd_amount_cents: -@canonical_transaction.amount_cents)

      if potential_wise_transfers.one?
        @suggested_wise_mapping = potential_wise_transfers.first
      end
    end

    already_mapped_to_wise = @canonical_transaction.local_hcb_code&.wise_transfer?

    wise_id_suffix = WiseTransfer.refunded_wise_id_suffix(@canonical_transaction) if @canonical_transaction.amount_cents.positive? && !already_mapped_to_wise

    if wise_id_suffix
      amount = @canonical_transaction.amount_cents
      by_wise_id = returnable_wise_transfers(amount_cents: amount).where("wise_transfers.wise_id LIKE ?", "%#{wise_id_suffix}")
      narrowed = by_wise_id.one? ? by_wise_id : by_wise_id.where(usd_amount_cents: WiseTransfer.return_amount_range(amount))

      @suggested_wise_return = narrowed.first if narrowed.one?
    end

    # Mapping confirm message
    @mapping_confirm_msg = if !@canonical_transaction.local_hcb_code.unknown?
                             "Woaaahaa! 😯 This seems like a transaction that SHOULD NOT be manually mapped! Are you sure you want to do this? 👀"
                           elsif @canonical_transaction.amount_cents.abs >= 5_000_00 # $5k
                             "Are you really really sure you want to map this transaction? 🤔 it seems like a big one :)"
                           end

    render_process_screen
  end

  def events
    @page = params[:page] || 1
    @per = safe_per(100)
    @csv_export = params[:format] == "csv"

    @events = filtered_events
    return if redirect_to_sole_quick_result(@events) { |event| event_path(event) }

    @count = @events.count

    respond_to do |format|
      format.html do
        @events = @events.page(@page).per(@per)
        @active_teenager_counts = OrganizerPosition.joins(:user).where(event_id: @events.map(&:id)).merge(User.active_teenager).group(:event_id).count
      end
      format.csv { render csv: @events }
    end
  end

  def event_process
    @event = Event.friendly.find(params[:id])

    render_process_screen
  end

  def event_new
  end

  def event_new_from_airtable
  end

  def event_create
    emails = [params[:organizer_email]].reject(&:empty?)

    ::EventService::Create.new(
      name: params[:name],
      emails:,
      is_signee: params[:is_signee] == "true",
      cosigner_email: params[:cosigner_email].presence,
      include_onboarding_videos: params[:include_videos].to_i == 1,
      country: params[:country],
      point_of_contact_id: params[:point_of_contact_id],
      approved: params[:approved].to_i == 1,
      is_public: params[:is_public].to_i == 1,
      plan: params[:plan],
      tags: params[:tags],
      risk_level: params[:risk_level]
    ).run

    redirect_to events_admin_index_path, flash: { success: "Successfully created #{params[:name]}" }
  rescue => e
    redirect_to event_new_admin_index_path, flash: { error: e.message }
  end

  def event_create_from_airtable
    record = ApplicationsTable.find(params[:airtable_record_id])
    application = record.fields
    country = ISO3166::Country.find_country_by_any_name(application["Event Location"])

    tags = []
    tags << EventTag::Tags::ORGANIZED_BY_TEENAGERS if application["TEEN"]

    if ["Robotics", "FIRST/Robotics", "FIRST - Argosy"].include?(application["Org Type"])
      tags << EventTag::Tags::ROBOTICS_TEAM
    end

    event = ::EventService::Create.new(
      name: application["Event Name"],
      country: country&.alpha2,
      point_of_contact_id: current_user.id,
      approved: true,
      tags:
    ).run

    record["HCB account URL"] = "https://hcb.hackclub.com/#{event.slug}"
    record["HCB ID"] = event.id

    record.save

    redirect_to event_path(event), flash: { success: "Successfully created #{event.name}" }
  rescue => e
    redirect_to event_new_from_airtable_admin_index_path, flash: { error: e.message }
  end

  def event_balance
    @balance = cache_event_metric(:balance) { @event.balance.to_i }
    render :event_balance, layout: false
  end

  def event_raised
    @frame_id = :raised

    @raised = case params[:period]
              when "ytd"
                @frame_id = :raised_ytd
                cache_event_metric(:raised_ytd) { @event.raised_ytd_cents }
              when "last_year"
                @frame_id = :raised_last_year
                cache_event_metric(:raised_last_year) { @event.raised_last_year_cents }
              else
                cache_event_metric(:raised) { @event.total_raised.to_i }
              end

    render :event_raised, layout: false
  end

  def event_toggle_approved
    @event = Event.friendly.find(params[:id])

    state = ::EventService::ToggleApproved.new(@event).run

    redirect_after_review event_process_admin_path(@event), flash: { success: "Successfully marked as #{state}" }
  rescue => e
    redirect_after_review event_process_admin_path(@event), flash: { error: e.message }
  end

  def event_reject
    @event = Event.friendly.find(params[:id])

    state = ::EventService::Reject.new(@event).run

    redirect_after_review event_process_admin_path(@event), flash: { success: "Event has been #{state}" }
  rescue => e
    redirect_after_review event_process_admin_path(@event), flash: { error: e.message }
  end

  def bank_fees
    @page = params[:page] || 1
    @per = safe_per(100)
    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.bank_fees
    else
      relation = BankFee
    end

    @count = relation.count
    @sum = relation.sum(:amount_cents)

    @bank_fees = relation.page(@page).per(@per).order("bank_fees.created_at desc")
  end

  def users
    @page = params[:page] || 1
    @per = safe_per(100)
    @q = params[:q].presence
    @access_level = params[:access_level]
    @event_id = params[:event_id].presence
    @referral_program_id = params[:referral_program_id].presence
    @locked = params[:locked] == "1"
    @params = params.permit(:page, :per, :q, :access_level, :event_id, :referral_program_id, :locked)

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.users
    else
      relation = User.all
    end
    relation = relation.includes(:events).includes(:card_grants)

    if @referral_program_id
      attribution_user_ids = Referral::Attribution.where(referral_program_id: @referral_program_id).pluck(:user_id)
      relation = relation.where(id: attribution_user_ids)
    end

    relation = relation.search_name(@q) if @q
    relation = relation.where(access_level: @access_level) if @access_level.present?
    relation = relation.where.not(locked_at: nil) if @locked
    return if redirect_to_sole_quick_result(relation) { |user| admin_user_path(user) }

    @count = relation.count

    @users = relation.order(created_at: :desc)
    @referral_programs = Referral::Program.all

    respond_to do |format|
      format.html do
        @users = @users.page(@page).per(@per)
      end
      format.csv { render csv: @users.includes(:stripe_cards, :emburse_cards) }
    end
  end

  def stripe_cards
    @page = params[:page] || 1
    @per = safe_per(20)

    @q = params[:q].presence

    @cards = StripeCard.includes(:event, :card_grant, stripe_cardholder: :user).order("stripe_cards.created_at desc")

    @cards = @cards.joins(stripe_cardholder: :user).where("users.full_name ILIKE :query OR users.email ILIKE :query OR stripe_cards.last4 ILIKE :query", query: "%#{User.sanitize_sql_like(@q)}%") if @q
    return if redirect_to_sole_quick_result(@cards) { |card| stripe_card_path(card) }

    @cards = @cards.page(@page).per(@per)
  end

  def bank_accounts
    relation = BankAccount

    @count = relation.count

    @bank_accounts = relation.all.order("id asc")

  end

  def raw_transactions
    @page = params[:page] || 1
    @per = safe_per(100)
    @unique_bank_identifier = params[:unique_bank_identifier].presence
    @bank_identifiers = known_bank_identifiers if admin_sidebar_layout?

    relation = RawCsvTransaction
    relation = relation.where(unique_bank_identifier: @unique_bank_identifier) if @unique_bank_identifier

    @count = relation.count

    @raw_transactions = relation.page(@page).per(@per).order("date_posted desc")
  end

  def raw_transaction_new
    @bank_identifiers = known_bank_identifiers if admin_sidebar_layout?
  end

  def raw_transaction_create
    ::RawCsvTransactionService::Create.new(
      unique_bank_identifier: params[:unique_bank_identifier],
      date: params[:date],
      memo: params[:memo],
      amount: params[:amount]
    ).run

    redirect_to raw_transactions_admin_index_path, flash: { success: "Success" }
  rescue => e
    # The redesign's form refills itself from these; the old one doesn't read them.
    retry_params = admin_sidebar_layout? ? params.permit(:unique_bank_identifier, :date, :memo, :amount) : {}
    redirect_to raw_transaction_new_admin_index_path(retry_params), flash: { error: e.message }
  end

  def raw_intrafi_transactions
    @page = params[:page] || 1
    @per = safe_per(100)

    @count = RawIntrafiTransaction.count
    @imported = flash[:imported_transactions] || []
    @raw_imported_file = flash[:file]

    @raw_intrafi_transactions = RawIntrafiTransaction.page(@page).per(@per).order("date_posted desc")
  end

  def raw_intrafi_transactions_import
    file = params[:file].read.force_encoding("UTF-8")

    transactions = []

    CSV.parse(file, headers: true) do |row|
      date_posted, memo, amount = row.to_h.values
      transactions << {
        date_posted: Date.strptime(date_posted, "%m/%d/%Y"),
        memo:,
        amount_cents: (amount.to_f * 100).to_i
      }
    end

    raw_intrafi_transactions = []

    ActiveRecord::Base.transaction do
      transactions.each do |tx|
        date_posted, memo, amount_cents = tx.values_at(:date_posted, :memo, :amount_cents)

        unless RawIntrafiTransaction.where(date_posted:, memo:, amount_cents:).exists?
          raw_intrafi_transactions << RawIntrafiTransaction.create!(date_posted:, memo:, amount_cents:)
        end
      end
    end

    # Auto map the transactions
    ::EventMappingEngine::Nightly.new.run

    duplicates = transactions.count - raw_intrafi_transactions.count

    redirect_to raw_intrafi_transactions_admin_index_path, flash: {
      success: "Successfully imported #{raw_intrafi_transactions.count} transactions (#{duplicates} duplicates)",
      imported_transactions: raw_intrafi_transactions.pluck(:id),
      file:
    }
  rescue => e
    redirect_to raw_intrafi_transactions_admin_index_path, flash: { error: e.message }
  end

  def ledger
    @page = params[:page] || 1
    @per = safe_per(100)
    @q = params[:q].presence
    @amount = params[:amount].presence
    @unmapped = params[:unmapped] != "0"
    @exclude_top_ups = params[:exclude_top_ups] == "1" ? true : nil
    @exclude_spending = params[:exclude_spending] == "1" ? true : nil
    @mapped_by_human = params[:mapped_by_human] == "1" ? true : nil
    @event_id = params[:event_id].presence
    @user_id = params[:user_id].presence

    relation = CanonicalTransaction.left_joins(:canonical_event_mapping)

    if @event_id
      @event = Event.find(@event_id)

      relation = relation.where("canonical_event_mappings.event_id = ?", @event.id)
    end

    if @q
      relation = relation.search_memo(@q)
    end

    if @amount
      if @amount.match /\A\d+\z/
        amount_cents = @amount.to_i
        relation = relation.where("amount_cents = ? or amount_cents = ?", amount_cents, -amount_cents)
      else
        case @amount.delete(" ")
        when ">0", ">=0"
          relation = relation.where("amount_cents >= 0")
        when "<0", "<=0"
          relation = relation.where("amount_cents <= 0")
        end
      end
    end

    relation = relation.unmapped if @unmapped
    relation = relation.where("amount_cents >= 0") if @exclude_spending
    relation = relation.not_stripe_top_up if @exclude_top_ups
    relation = relation.mapped_by_human if @mapped_by_human

    if @user_id
      @user = User.find(@user_id)
      sch_sid = @user&.stripe_cardholder&.stripe_id
      relation = relation.stripe_transaction
                         .where("raw_stripe_transactions.stripe_transaction->>'cardholder' = ?", sch_sid)
    end

    @count = relation.count

    @canonical_transactions = relation.preload(:local_hcb_code, :transaction_source, canonical_event_mapping: [:event, :user]).page(@page).per(@per).order(date: :desc)
  end

  def ledger_items
    @page = params[:page] || 1
    @per = safe_per(100)
    @amount = params[:amount].presence
    @q = params[:q].presence
    @unmapped = params[:unmapped] != "0"
    @nonzero = params[:nonzero] == "1" ? true : nil

    relation = if @q
                 Ledger::Item.where(id: @q)
                             .or(Ledger::Item.where(short_code: @q))
                             .or(Ledger::Item.where(id: HcbCode.where(hcb_code: @q).select(:ledger_item_id)))
                             .or(Ledger::Item.where(id: Ledger::Item.search_memo(@q).select(:id)))
               else
                 Ledger::Item.all
               end

    relation = relation.unmapped if @unmapped

    relation = relation.where(amount_cents: @amount.to_i).or(relation.where(amount_cents: -@amount.to_i)) if @amount
    relation = relation.where.not(amount_cents: 0) if @nonzero

    @count = relation.count

    @ledger_items = relation.includes(:primary_ledger, hcb_code: :event)
                            .page(@page).per(@per).order(datetime: :desc)
  end

  # Ledger items are addressed by hashid everywhere user-facing, but admin
  # tooling (Blazer, logs, the console) hands around raw database ids. This
  # resolves an id and sends the admin to the ledger item page.
  def ledger_item
    item = Ledger::Item.find_by!(id: params[:id])

    redirect_to ledger_item_path(item)
  end

  def event_search
    @q = params[:q].presence
    events = @q.present? ? Event.search_name(@q) : Event.all
    events = combobox_page(events.order(Event::CUSTOM_SORT).select(:id, :name, :slug))

    render json: events.map { |event|
      { value: event.id.to_s, label: helpers.combobox_display(event), sublabel: event.slug, badge: helpers.combobox_badge(event) }
    }
  end

  def user_search
    @q = params[:q].presence
    users = @q.present? ? User.search_name(@q) : User.order(:full_name, :id)
    users = combobox_page(users.select(:id, :full_name, :email))

    # A nameless user is already labelled by their email.
    render json: users.map { |user|
      { value: user.id.to_s, label: helpers.combobox_display(user), sublabel: (user.email if user.full_name.present?), badge: helpers.combobox_badge(user) }
    }
  end

  def wise_transfer_return_search
    @q = params[:q].presence&.strip&.delete_prefix("#")
    canonical_transaction = CanonicalTransaction.find(params[:canonical_transaction_id])

    wise_transfers = if @q.present?
                       like = "%#{WiseTransfer.sanitize_sql_like(@q)}%"
                       returnable_wise_transfers(amount_cents: canonical_transaction.amount_cents).left_joins(:event).where(
                         "wise_transfers.id::text = :q OR wise_transfers.wise_id ILIKE :like OR " \
                         "wise_transfers.recipient_name ILIKE :like OR wise_transfers.recipient_email ILIKE :like OR " \
                         "events.name ILIKE :like",
                         q: @q, like:
                       )
                     else
                       recommended_wise_returns(canonical_transaction)
                     end

    render json: combobox_page(wise_transfers).map { |wise_transfer|
      {
        value: wise_transfer.id.to_s,
        label: helpers.combobox_display(wise_transfer),
        sublabel: [wise_transfer.combobox_sublabel, ("⚠️ refund already mapped" if wise_transfer.refund_received?)].compact.join(" · "),
        badge: helpers.combobox_badge(wise_transfer),
        return_reason: wise_transfer.return_reason,
        warning: wise_transfer.return_mapping_warnings(canonical_transaction).join("\n\n").presence
      }
    }
  end

  def pending_ledger
    @page = params[:page] || 1
    @per = safe_per(100)
    @q = params[:q].presence
    @unsettled = params[:unsettled] == "1" ? true : nil
    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.canonical_pending_transactions.includes(:canonical_pending_event_mapping)
    else
      relation = CanonicalPendingTransaction.includes(:canonical_pending_event_mapping)
    end

    if @q
      if @q.to_f.nonzero?
        @q = (@q.to_f * 100).to_i

        relation = relation.where("amount_cents = ? or amount_cents = ?", @q, -@q)
      else
        case @q.delete(" ")
        when ">0", ">=0"
          relation = relation.where("amount_cents >= 0")
        when "<0", "<=0"
          relation = relation.where("amount_cents <= 0")
        else
          relation = relation.search_memo(@q)
        end
      end
    end

    relation = relation.unsettled if @unsettled

    # Preload transaction categories
    relation = relation.preload(:category, :local_hcb_code)

    @count = relation.count

    @canonical_pending_transactions = relation.page(@page).per(@per).order("date desc")
  end

  def ach
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @pending = params[:pending] == "1" ? true : nil
    @start_date, @end_date = filter_date_range
    @exclude_reimbursements = params[:exclude_reimbursements] == "1" ? true : nil

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.ach_transfers.includes(:event)
    else
      relation = AchTransfer.includes(:event)
    end

    if @q
      if @q.to_f.nonzero?
        @q = (@q.to_f * 100).to_i

        relation = relation.where("amount = ? or amount = ?", @q, -@q)
      else
        case @q.delete(" ")
        when ">0", ">=0"
          relation = relation.where("amount >= 0")
        when "<0", "<=0"
          relation = relation.where("amount <= 0")
        else
          relation = relation.search_recipient(@q)
        end
      end
    end

    relation = relation.pending if @pending
    relation = relation.where.missing(:reimbursement_payout_holding) if @exclude_reimbursements

    relation = relation.where("ach_transfers.created_at >= ?", @start_date.beginning_of_day) if @start_date
    relation = relation.where("ach_transfers.created_at <= ?", @end_date.end_of_day) if @end_date

    @count = relation.count
    @ach_transfers = relation.page(@page).per(@per).order(
      Arel.sql("ach_transfers.aasm_state = 'pending' DESC"),
      "created_at desc"
    )
    @hcb_codes = admin_popover_hcb_codes(@ach_transfers, &:hcb_code)

  end

  def reimbursements
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @pending = params[:pending] == "1" ? true : nil
    @failed = params[:failed] == "1" ? true : nil

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.reimbursement_reports.includes(:event, user: :comments).visible
    else
      relation = Reimbursement::Report.includes(:event, user: :comments).visible
    end

    relation = relation.search(@q) if @q

    relation = relation.reimbursement_requested if @pending

    relation = relation.includes(:payout_holding).where(payout_holding: { aasm_state: :failed }) if @failed

    @unprocessed_wise_report_ids = Reimbursement::Report
                                   .where(id: Reimbursement::PayoutHolding.settled.or(Reimbursement::PayoutHolding.pending).select(:reimbursement_reports_id))
                                   .where(user_id: User.joins(legal_entities: :payout_methods)
                                                       .where(legal_entities: { entity_type: "person" })
                                                       .where(legal_entity_payout_methods: { default: true, details_type: "LegalEntity::PayoutMethod::WiseTransfer" })
                                                       .select(:id))
                                   .select(:id)
                                   .pluck(:id)

    reports = Reimbursement::Report.arel_table
    pending = reports[:aasm_state].in(Reimbursement::Report::PENDING_STATES)
    pending_requested_at = Arel::Nodes::Case.new.when(pending).then(reports[:reimbursement_requested_at])

    @count = relation.count
    # Pending reports come first, oldest request first. The CASE is NULL for
    # closed reports, so they fall through to the newest-first keys below.
    @reports = relation.page(@page).per(@per).order(
      @unprocessed_wise_report_ids.any? ? Arel.sql("CASE WHEN reimbursement_reports.id IN (#{@unprocessed_wise_report_ids.join(',')}) THEN 1 ELSE 0 END DESC") : nil,
      Arel.sql("reimbursement_reports.aasm_state = 'reimbursement_requested' DESC"),
      pending.desc,
      pending_requested_at.asc.nulls_last,
      Arel.sql("reimbursement_reports.reimbursement_requested_at DESC NULLS LAST"),
      Arel.sql("reimbursement_reports.created_at DESC")
    )

  end

  def stripe_card_personalization_designs
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @pending = params[:pending] == "1"
    @unlisted = params[:unlisted] == "1"

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.stripe_card_personalization_designs.includes(:event)
    else
      relation = StripeCard::PersonalizationDesign.includes(:event)
    end

    relation = relation.search(@q) if @q
    relation = relation.under_review if @pending
    relation = relation.unlisted if @unlisted

    @count = relation.count
    relation = relation.page(@page).per(@per).order(
      Arel.sql("stripe_status = 'review' DESC"),
      "stripe_card_personalization_designs.created_at desc"
    )

    @common_designs = StripeCard::PersonalizationDesign.includes(:event).common
    @designs = relation

  end

  def stripe_card_personalization_design_new
  end

  def stripe_card_personalization_design_create
    if params[:logo].blank?
      return redirect_to stripe_card_personalization_design_new_admin_index_path(name: params[:name], color: params[:color]),
                         flash: { error: "A PNG logo is required." }
    end

    ::StripeCardService::PersonalizationDesign::Create.new(
      file: params[:logo],
      color: params[:color].to_sym,
      name: params[:name],
      common: params[:common].to_i == 1,
    ).run

    redirect_to stripe_card_personalization_designs_admin_index_path, flash: { success: "Successfully created #{params[:name]}" }
  rescue => e
    Rails.error.report(e)
    redirect_to stripe_card_personalization_design_new_admin_index_path(name: params[:name], color: params[:color]),
                flash: { error: e.message }
  end

  def ach_start_approval
    @ach_transfer = AchTransfer.find(params[:id])

    render_process_screen
  end

  def ach_approve
    ach_transfer = AchTransfer.find(params[:id])
    return unless enforce_sudo_mode

    ensure_legal_entity_payable!(ach_transfer, classification: params[:classification])
    ach_transfer.approve!(current_user)

    redirect_after_review ach_start_approval_admin_path(ach_transfer), flash: { success: "Success" }
  rescue Faraday::Error => e
    redirect_to ach_start_approval_admin_path(params[:id]), flash: { error: "Something went wrong: #{ColumnService.error_to_admin_message(e)}" }
  rescue => e
    redirect_to ach_start_approval_admin_path(params[:id]), flash: { error: e.message }
  end

  def ach_send_realtime
    ach_transfer = AchTransfer.find(params[:id])
    return unless enforce_sudo_mode

    ensure_legal_entity_payable!(ach_transfer, classification: params[:classification])
    ach_transfer.approve!(current_user, send_realtime: true)

    redirect_after_review ach_start_approval_admin_path(ach_transfer), flash: { success: "Success - sent in realtime" }
  rescue Faraday::Error => e
    redirect_to ach_start_approval_admin_path(params[:id]), flash: { error: "Something went wrong: #{ColumnService.error_to_admin_message(e)}" }
  rescue => e
    redirect_to ach_start_approval_admin_path(params[:id]), flash: { error: e.message }
  end

  def ach_reject
    ach_transfer = AchTransfer.find(params[:id])
    ach_transfer.mark_rejected!(current_user)
    ach_transfer.ledger_item.comments.create(content: params[:comment], user: current_user, action: :rejected_transfer) if params[:comment]

    redirect_after_review ach_start_approval_admin_path(ach_transfer), flash: { success: "Success" }
  rescue => e
    redirect_to ach_start_approval_admin_path(params[:id]), flash: { error: e.message }
  end

  def disbursement_process
    @disbursement = Disbursement.find(params[:id])

    render_process_screen
  end

  def disbursement_approve
    disbursement = Disbursement.find(params[:id])
    authorize! disbursement, to: :approve?
    return unless enforce_sudo_mode

    disbursement.approve_by_admin(current_user)

    redirect_after_review disbursement_process_admin_path(disbursement), flash: { success: "Success" }
  rescue Authz::NotAuthorized
    raise
  rescue => e
    Rails.error.report(e)
    redirect_to disbursement_process_admin_path(params[:id]), flash: { error: e.message }
  end

  def disbursement_reject
    disbursement = Disbursement.find(params[:id])
    authorize! disbursement, to: :reject?

    disbursement.mark_rejected!(current_user)

    hcb_code = disbursement.local_hcb_code
    (hcb_code.ledger_item || hcb_code).comments.create(content: params[:comment], user: current_user, action: :rejected_transfer) if params[:comment]

    redirect_after_review disbursement_process_admin_path(disbursement), flash: { success: "Success" }
  rescue Authz::NotAuthorized
    raise
  rescue => e
    Rails.error.report(e)
    redirect_to disbursement_process_admin_path(params[:id]), flash: { error: e.message }
  end

  def checks
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @in_transit = params[:in_transit] == "1" ? true : nil
    @start_date, @end_date = filter_date_range

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.checks.includes(lob_address: :event)
    else
      relation = Check.includes(lob_address: :event)
    end

    if @q
      if @q.to_f.nonzero?
        @q = (@q.to_f * 100).to_i

        relation = relation.where("amount = ? or amount = ?", @q, -@q)
      else
        case @q.delete(" ")
        when ">0", ">=0"
          relation = relation.where("amount >= 0")
        when "<0", "<=0"
          relation = relation.where("amount <= 0")
        else
          relation = relation.search_recipient(@q)
        end
      end
    end

    relation = relation.in_transit if @in_transit

    relation = relation.where("checks.created_at >= ?", @start_date.beginning_of_day) if @start_date
    relation = relation.where("checks.created_at <= ?", @end_date.end_of_day) if @end_date

    @count = relation.count
    @checks = relation.includes(:event).page(@page).per(@per).order(
      Arel.sql("aasm_state = 'pending' DESC"),
      "created_at desc"
    )
    @hcb_codes = admin_popover_hcb_codes(@checks, &:hcb_code)

  end

  def increase_checks
    @page = params[:page] || 1
    @per = safe_per(20)
    @exclude_reimbursements = params[:exclude_reimbursements] == "1" ? true : nil

    relation = IncreaseCheck.all
    relation = relation.where.missing(:reimbursement_payout_holding) if @exclude_reimbursements

    @checks = relation.includes(:event, ledger_item: [:hcb_code, :primary_ledger]).page(@page).per(@per).order(
      Arel.sql("increase_checks.aasm_state = 'pending' DESC"),
      "created_at desc"
    )

  end

  def increase_check_process
    @check = IncreaseCheck.find(params[:id])
    if !@check.pending?
      # check papertrail for user who took action to move from pending to new state by searching the jsonb object
      approval_attempt = @check.versions.where("object_changes->'aasm_state'->>0 = 'pending'").where("object_changes->'aasm_state'->>1 = 'approved'").order(created_at: :desc).first
      @approver = User.find_by(id: approval_attempt.whodunnit) if approval_attempt
    end

    render_process_screen
  end

  def paypal_transfers
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @event = Event.find_by(id: params[:event_id]) if params[:event_id].present?

    @paypal_transfers = PaypalTransfer.all

    @paypal_transfers = @paypal_transfers.search_recipient(@q) if @q

    @paypal_transfers.where(event_id: @event_id) if @event_id

    @paypal_transfers = @paypal_transfers.includes(:event, ledger_item: [:hcb_code, :primary_ledger]).page(@page).per(@per).order(
      Arel.sql("aasm_state = 'pending' DESC"),
      "created_at desc"
    )

  end

  def paypal_transfer_process
    @paypal_transfer = PaypalTransfer.find(params[:id])

    render_process_screen
  end

  def wires
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @start_date, @end_date = filter_date_range
    @exclude_reimbursements = params[:exclude_reimbursements] == "1" ? true : nil

    @event = Event.find_by(id: params[:event_id]) if params[:event_id].present?

    @wires = Wire.all

    @wires = @wires.search_recipient(@q) if @q

    @wires = @wires.where(event_id: @event.id) if @event
    @wires = @wires.where.missing(:reimbursement_payout_holding) if @exclude_reimbursements

    @wires = @wires.where("wires.created_at >= ?", @start_date.beginning_of_day) if @start_date
    @wires = @wires.where("wires.created_at <= ?", @end_date.end_of_day) if @end_date

    @wires = @wires.includes(:event, ledger_item: [:hcb_code, :primary_ledger]).page(@page).per(@per).order(
      Arel.sql("wires.aasm_state = 'pending' DESC"),
      "created_at desc"
    )

  end

  def wise_transfers
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @event_id = params[:event_id].presence
    @status = WiseTransfer.aasm.states.collect(&:name).include?(params[:status]&.to_sym) ? params[:status] : nil
    @start_date, @end_date = filter_date_range
    @exclude_reimbursements = params[:exclude_reimbursements] == "1" ? true : nil

    @event = Event.find_by(id: params[:event_id]) if params[:event_id].present?

    @wise_transfers = WiseTransfer.all

    @wise_transfers = @wise_transfers.search_recipient(@q) if @q

    @wise_transfers = @wise_transfers.where(event_id: @event_id) if @event_id
    @wise_transfers = @wise_transfers.where(aasm_state: @status) if @status
    @wise_transfers = @wise_transfers.where.missing(:reimbursement_payout_holding) if @exclude_reimbursements

    @wise_transfers = @wise_transfers.where("wise_transfers.created_at >= ?", @start_date.beginning_of_day) if @start_date
    @wise_transfers = @wise_transfers.where("wise_transfers.created_at <= ?", @end_date.end_of_day) if @end_date

    @wise_transfers = @wise_transfers.includes(:event, ledger_item: [:hcb_code, :primary_ledger]).page(@page).per(@per).order(
      Arel.sql("wise_transfers.aasm_state = 'pending' DESC"),
      Arel.sql("wise_transfers.aasm_state = 'approved' DESC"),
      "created_at desc"
    )
  end

  def wire_process
    @wire = Wire.find(params[:id])
    if !@wire.pending?
      # check papertrail for user who took action to move from pending to new state by searching the jsonb object
      approval_attempt = @wire.versions.where("object_changes->'aasm_state'->>0 = 'pending'").where("object_changes->'aasm_state'->>1 = 'approved'").order(created_at: :desc).first
      @approver = User.find_by(id: approval_attempt.whodunnit) if approval_attempt
    end

    render_process_screen
  end

  def wire_lookup
    @uetr = params[:uetr].presence
    return if @uetr.blank?

    unless Wire::UETR.valid?(@uetr)
      flash.now[:error] = "That isn't a valid UETR or Column transfer ID."
      @uetr = nil
      return
    end

    @wire = Wire.find_by(uetr: @uetr)
    @tracking = Wire::UETR::Tracking.new(Wire::UETR.lookup(@uetr))

    begin
      @transfer = Wire::UETR::Transfer.fetch(@tracking.id || @wire&.column_id)
    rescue Faraday::Error => e
      Rails.error.report(e)
    end
  rescue Faraday::Error => e
    Rails.error.report(e)
    flash.now[:error] = "Something went wrong: #{ColumnService.error_to_admin_message(e)}"
  end

  def wise_transfer_process
    @wise_transfer = WiseTransfer.find(params[:id])

    render_process_screen
  end

  def applications
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @include_archived = params[:include_archived] == "1" ? true : nil

    @applications = Event::Application.all.includes(:user)
    @applications = @applications.not_archived unless @include_archived
    @applications = @applications.search_name_or_email(@q) if @q

    @applications = @applications.page(@page).per(@per).order(
      Arel.sql("aasm_state = 'submitted' DESC"),
      Arel.sql("aasm_state = 'approved' DESC"),
      "created_at desc"
    )
  end

  def donations
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @ip_address = params[:ip_address].presence
    @user_agent = params[:user_agent].presence
    @deposited = params[:deposited] == "1" ? true : nil
    @in_transit = params[:in_transit] == "1" ? true : nil
    @failed = params[:failed] == "1" ? true : nil
    @missing_payout = params[:missing_payout] == "1" ? true : nil
    @missing_fee_reimbursement = params[:missing_fee_reimbursement] == "1" ? true : nil

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.donations.includes(:event)
    else
      relation = Donation.includes(:event)
    end

    if @q
      if @q.to_f.nonzero?
        @q = (@q.to_f * 100).to_i

        relation = relation.where("amount = ? or amount = ?", @q, -@q)
      else
        relation = relation.search_name(@q)
      end
    end

    relation = relation.where(ip_address: @ip_address) if @ip_address
    relation = relation.where("user_agent ILIKE ?", "%#{Donation.sanitize_sql_like(@user_agent)}%") if @user_agent
    relation = relation.deposited if @deposited
    relation = relation.in_transit if @in_transit
    relation = relation.failed if @failed
    relation = relation.missing_payout if @missing_payout
    relation = relation.missing_fee_reimbursement if @missing_fee_reimbursement

    @count = relation.count
    @donations = relation.page(@page).per(@per).order("created_at desc")
    @hcb_codes = admin_popover_hcb_codes(@donations, &:hcb_code)

  end

  def recurring_donations
    @active = params[:active] == "1" ? true : nil
    @canceled = params[:canceled] == "1" ? true : nil

    @event_id = params[:event_id].presence

    @event = Event.find_by(id: params[:event_id]) if params[:event_id].present?

    relation = RecurringDonation.includes(:event).where.not(stripe_status: [:incomplete, :incomplete_expired])

    relation = relation.active if @active
    relation = relation.canceled if @canceled

    relation = relation.where(event_id: @event_id) if @event_id

    @donations = relation.page(params[:page]).per(safe_per(20)).order(created_at: :desc)

  end

  def fee_revenues
    @page = params[:page] || 1
    @per = safe_per(20)

    @uncharged_fees_events = FeeRevenueService::UnchargedFeeBalances.new.run
    @total_pending_fees = @uncharged_fees_events.sum { |item| item[:balance] }

    relation = FeeRevenue.all

    @count = relation.count
    @fee_revenues = relation.page(@page).per(@per).order("created_at desc")
  end

  def disbursements
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @reviewing = params[:reviewing] == "1" ? true : nil
    @pending = params[:pending] == "1" ? true : nil
    @processing = params[:processing] == "1" ? true : nil
    @start_date, @end_date = filter_date_range

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.disbursements.includes(:source_event, :event)
    else
      relation = Disbursement.includes(:source_event, :event)
    end

    if @q
      if @q.to_f.nonzero?
        @q = (@q.to_f * 100).to_i

        relation = relation.where("amount = ? or amount = ?", @q, -@q)
      else
        relation = relation.search_name(@q)
      end
    end

    relation = relation.pending if @pending
    relation = relation.reviewing if @reviewing
    relation = relation.processing if @processing
    relation = relation.where("disbursements.created_at >= ?", @start_date.beginning_of_day) if @start_date
    relation = relation.where("disbursements.created_at <= ?", @end_date.end_of_day) if @end_date

    @count = relation.count
    @disbursements = relation.page(@page).per(@per).order(
      Arel.sql("aasm_state = 'reviewing' DESC"),
      "created_at desc"
    )
    @hcb_codes = admin_popover_hcb_codes(@disbursements, &:outgoing_hcb_code)

  end

  def disbursement_new
    redirect_to new_disbursement_path
  end

  def hcb_codes
    @params = params.permit(:page, :per, :q, :has_receipt, :start_date, :end_date)
    @page = @params[:page] || 1
    @per = safe_per(20)
    @q = @params[:q].presence
    @has_receipt = @params[:has_receipt]
    @start_date, @end_date = filter_date_range

    relation = HcbCode

    relation = relation.where("hcb_codes.hcb_code ILIKE ?", "%#{@q}%") if @q
    relation = relation.joins(:ledger_item).merge(Ledger::Item.missing_receipt) if @has_receipt == "no"
    relation = relation.has_receipt_or_marked_no_or_lost if @has_receipt == "yes"
    relation = relation.lost_receipt if @has_receipt == "lost"

    relation = relation.where("hcb_codes.created_at >= ?", @start_date.beginning_of_day) if @start_date
    relation = relation.where("hcb_codes.created_at <= ?", @end_date.end_of_day) if @end_date

    @count = relation.count
    @hcb_codes = relation.order("hcb_codes.created_at desc")

    respond_to do |format|
      format.html do
        @hcb_codes = @hcb_codes.includes(
          :event,
          :comments,
          :receipts,
          canonical_pending_transactions: :event,
          canonical_transactions: :event
        ).page(@page).per(@per)
      end
      format.csv { render csv: @hcb_codes }
    end
  end

  def invoices
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @number = params[:number].presence
    @open = params[:open] == "1" ? true : nil
    @paid = params[:paid] == "1" ? true : nil
    @missing_payout = params[:missing_payout] == "1" ? true : nil
    @missing_fee_reimbursement = params[:missing_fee_reimbursement] == "1" ? true : nil
    @past_due = params[:past_due] == "1" ? true : nil
    @voided = params[:voided] == "1" ? true : nil

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.invoices
    else
      relation = Invoice
    end

    if @q
      if @q.to_f.nonzero?
        @q = (@q.to_f * 100).to_i

        relation = relation.where("amount_due = ? or amount_due = ?", @q, -@q)
      else
        relation = relation.search_description(@q)
      end
    end

    relation = relation.where(number: @number) if @number

    relation = relation.open_v2 if @open
    relation = relation.paid_v2 if @paid
    relation = relation.missing_payout if @missing_payout
    relation = relation.missing_fee_reimbursement if @missing_fee_reimbursement
    relation = relation.past_due if @past_due
    relation = relation.void_v2 if @voided


    @count = relation.count
    @invoices = relation.includes(:event, :sponsor).page(@page).per(@per).order(created_at: :desc)
    @hcb_codes = admin_popover_hcb_codes(@invoices, &:hcb_code)

  end

  def invoice_process
    @invoice = Invoice.find(params[:id])

    render_process_screen
  end

  def invoice_mark_paid
    @invoice = Invoice.find(params[:id])

    unless @invoice.open?
      return redirect_to invoice_process_admin_path(@invoice),
                         flash: { error: "Only open invoices can be marked paid. This one is #{@invoice.status.to_s.humanize(capitalize: false)}." }
    end

    ::InvoiceService::MarkPaid.new(
      invoice_id: @invoice.id,
      reason: params[:reason],
      attachment: params[:attachment],
      user: current_user
    ).run

    redirect_after_review invoices_admin_index_path, flash: { success: "Marked invoice #{@invoice.number} as paid" }
  rescue ActiveRecord::RecordNotFound, Governance::Admin::Transfer::ApprovalAttempt::DeniedError
    # Let the 404 and Admin::TransferApprovable's quiet denial redirect handle these.
    raise
  rescue => e
    Rails.error.report(e)
    redirect_to invoice_process_admin_path(@invoice), flash: { error: e.message }
  end

  def sponsors
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.sponsors
    else
      relation = Sponsor
    end

    relation = relation.search_name(@q) if @q

    @count = relation.count
    @sponsors = relation.page(@page).per(@per).order("created_at desc")

  end

  def google_workspaces
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @needs_ops_review = params[:needs_ops_review] == "1" ? true : nil
    @configuring = params[:configuring] == "1" ? true : nil
    @verification_error = params[:verification_error] == "1" ? true : nil
    @revocation_present = params[:revocation_present] == "1" ? true : nil
    @pending_deletion = params[:pending_deletion] == "1" ? true : nil

    @event_id = params[:event_id].presence

    if @event_id
      @event = Event.find(@event_id)

      relation = @event.g_suites
    else
      relation = GSuite.includes(:event)
    end

    relation = relation.search_domain(@q) if @q
    relation = relation.needs_ops_review if @needs_ops_review
    relation = relation.configuring if @configuring
    relation = relation.verification_error if @verification_error
    relation = relation.where.associated(:revocation) if @revocation_present
    relation = relation.joins(:revocation).where(revocation: { aasm_state: "revoked" }) if @pending_deletion

    @count = relation.count
    @g_suites = relation.page(@page).per(@per).order("g_suites.created_at desc")

  end

  def google_workspace_process
    @g_suite = GSuite.find(params[:id])

    render_process_screen
  end

  def google_workspace_approve
    @g_suite = GSuite.find(params[:id])

    has_existing_key = @g_suite.verification_key.present?

    GSuite::SetVerificationKeyJob.perform_later(@g_suite.id)

    redirect_to google_workspace_process_admin_path(@g_suite), flash: { success: "#{has_existing_key ? 'Updated verification key' : 'Approved'} (it may take a few seconds for the dashboard to reflect this change)" }
  end

  def google_workspace_verify
    @g_suite = GSuite.find(params[:id])

    GSuiteService::Verify.new(g_suite_id: @g_suite.id).run

    redirect_to google_workspace_process_admin_path(@g_suite), flash: { success: "Verification in progress. It may take a few minutes for this domain to reflect an updated verification status." }
  end

  def google_workspaces_verify_all
    GSuite::VerifyAllJob.perform_later

    redirect_to google_workspaces_admin_index_path, flash: { success: "Verification in progress. It may take a few minutes for domains to reflect updated verification statuses." }
  end

  def google_workspace_update
    @g_suite = GSuite.find(params[:id])

    begin
      @g_suite = GSuiteService::Update.new(
        g_suite_id: @g_suite.id,
        domain: @g_suite.domain,
        verification_key: params[:verification_key],
        dkim_key: params[:dkim_key],
        max_accounts: params[:max_accounts]
      ).run

      redirect_to google_workspace_process_admin_path(@g_suite), flash: { success: "Success" }
    rescue ActiveRecord::RecordInvalid => e
      redirect_to google_workspace_process_admin_path(@g_suite), flash: { error: e.record.errors.full_messages.to_sentence }
    end
  end

  def google_workspace_toggle_revocation_immunity
    @g_suite = GSuite.find(params[:id])

    if @g_suite.update(immune_to_revocation: !@g_suite.immune_to_revocation)
      flash[:success] = "Revocation immunity was successfully updated."
    else
      flash[:error] = "Revocation immunity could not be updated."
    end
    redirect_to google_workspace_process_admin_path(@g_suite)
  end

  def set_event
    ActiveRecord::Base.transaction do
      @canonical_transaction = ::CanonicalTransactionService::SetEvent.new(canonical_transaction_id: params[:id], event_id: params[:event_id], user: current_user).run

      # No organization picked means unmap: a nil ledger removes the primary mapping.
      event = Event.find_by(id: params[:event_id])
      ledger = Ledger.find_or_create_by!(primary: true, event:) if event

      Ledger::Mapping.map_primary!(ledger:, ledger_item: @canonical_transaction.ledger_item, mapped_by: current_user)
    end

    redirect_after_mapping(@canonical_transaction)
  rescue => e
    redirect_after_mapping(params[:id], error: e.message)
  end

  def set_event_multiple_transactions
    ActiveRecord::Base.transaction do
      params.each do |key, value|
        next unless value == "1" && CanonicalTransaction.find(key)

        begin
          @canonical_transaction = ::CanonicalTransactionService::SetEvent.new(
            canonical_transaction_id: key,
            event_id: params[:event_id],
            user: current_user
          ).run

          event = Event.find_by(id: params[:event_id])
          ledger = Ledger.find_or_create_by!(primary: true, event:) if event

          Ledger::Mapping.map_primary!(ledger:, ledger_item: @canonical_transaction.ledger_item, mapped_by: current_user)
        rescue => e
          return redirect_to ledger_admin_index_path, flash: { error: e.message }
        end
      end
    end
    redirect_back fallback_location: ledger_admin_index_path
  end

  def set_wise_transfer
    ActiveRecord::Base.transaction do
      # Locked so a double submit can't settle the transfer twice.
      wise_transfer = WiseTransfer.lock.find(params[:wise_transfer_id])
      canonical_transaction = CanonicalTransaction.lock.find(params[:id])

      raise ArgumentError, "Only outgoing transactions can be mapped to a Wise transfer." unless canonical_transaction.amount_cents.negative?

      if canonical_transaction.transaction_source_type == WiseTransfer.name
        raise ArgumentError, "This transaction is already mapped to Wise transfer ##{canonical_transaction.transaction_source_id}."
      end

      raise ArgumentError, "Wise transfer ##{wise_transfer.id} is #{wise_transfer.aasm_state}, so it isn't waiting for its outgoing transaction." unless wise_transfer.sent?

      canonical_transaction = CanonicalTransactionService::SetEvent.new(
        canonical_transaction_id: canonical_transaction.id,
        event_id: wise_transfer.event.id,
        user: current_user
      ).run

      safely do
        ledger = Ledger.find_or_create_by!(primary: true, event_id: wise_transfer.event.id)

        # The transfer's pending transaction owns the ledger item this all ends
        # up on: settling below re-points the canonical transaction onto it and
        # abandons the one it arrived with. Mapping that abandoned item instead
        # would lose the admin's mapping, and the system would remap the
        # surviving item on commit.
        Ledger::Mapping.map_primary!(ledger:, ledger_item: wise_transfer.canonical_pending_transaction.ledger_item, mapped_by: current_user)
      end

      CanonicalPendingTransactionService::Settle.new(
        canonical_transaction:,
        canonical_pending_transaction: wise_transfer.canonical_pending_transaction
      ).run!

      canonical_transaction.update!(hcb_code: wise_transfer.hcb_code, transaction_source_type: "WiseTransfer", transaction_source_id: wise_transfer.id)

      wise_transfer.mark_deposited!

      redirect_after_mapping(canonical_transaction)
    end
  rescue *WISE_MAPPING_ERRORS => e
    redirect_after_mapping(params[:id], error: e.message)
  end

  def set_wise_transfer_return
    ActiveRecord::Base.transaction do
      # Locked so a double submit can't fail the transfer, and email about it, twice.
      wise_transfer = WiseTransfer.lock.find(params[:wise_transfer_id])
      canonical_transaction = CanonicalTransaction.lock.find(params[:id])
      ledger_item = wise_transfer.settled_ledger_item

      raise ArgumentError, "Only incoming transactions can be mapped as a Wise return." unless canonical_transaction.amount_cents.positive?

      if canonical_transaction.transaction_source_type == WiseTransfer.name
        raise ArgumentError, "This transaction is already mapped as the return of Wise transfer ##{canonical_transaction.transaction_source_id}."
      end

      # Prevents us from refunding the org twice
      unless wise_transfer.debit_mapped?
        raise ArgumentError, "Wise transfer ##{wise_transfer.id} was marked failed without being debited, so #{wise_transfer.event.name} already has its money back." if wise_transfer.failed?

        raise ArgumentError, "Map the outgoing transaction to Wise transfer ##{wise_transfer.id} first."
      end
      raise ArgumentError, "Wise transfer ##{wise_transfer.id} has no ledger item." if ledger_item.nil?
      raise ArgumentError, "Enter a failure reason." if params[:reason].blank? && wise_transfer.return_reason.blank?

      canonical_transaction.update!(
        hcb_code: wise_transfer.hcb_code,
        transaction_source_type: "WiseTransfer",
        transaction_source_id: wise_transfer.id,
        ledger_item:
      )

      CanonicalTransactionService::SetEvent.new(
        canonical_transaction_id: canonical_transaction.id,
        event_id: wise_transfer.event.id,
        user: current_user
      ).run

      safely do
        ledger = Ledger.find_or_create_by!(primary: true, event_id: wise_transfer.event.id)

        Ledger::Mapping.map_primary!(ledger:, ledger_item:, mapped_by: current_user)
      end

      # A transfer that had already failed, from its process page or an earlier
      # refund, has emailed the report's user about it.
      already_notified = wise_transfer.failed?

      # A reason entered here replaces the one given when the transfer was marked failed.
      reason = params[:reason].presence || wise_transfer.return_reason
      if wise_transfer.may_mark_failed?
        wise_transfer.mark_failed!(reason, refunded: true)
      elsif reason != wise_transfer.return_reason
        wise_transfer.update!(return_reason: reason)
      end

      wise_transfer.cancel_reimbursement(reason, returned: true, already_notified:)

      redirect_after_mapping(canonical_transaction)
    end
  rescue *WISE_MAPPING_ERRORS => e
    redirect_after_mapping(params[:id], error: e.message)
  end

  def audit
    @topups = StripeService::Topup.list[:data]
  end

  def bookkeeping
  end

  def request_balance_export
    ExportJob.perform_later(export_id: Export::Event::Balances.create(requested_by: current_user, end_date: params[:end_date].presence).id)
    flash[:success] = "We've emailed you an export of all HCB organizations' balances."
    redirect_back(fallback_location: root_path)
  end

  def request_canonical_transaction_balance_export
    ExportJob.perform_later(export_id: Export::Event::CanonicalTransactionBalances.create(requested_by: current_user, end_date: params[:end_date].presence).id)
    flash[:success] = "We've emailed you an export of all HCB organizations' canonical transaction balances."
    redirect_back(fallback_location: root_path)
  end

  def balances
    @start_date = params[:start_date].present? ? Date.parse(params[:start_date]).beginning_of_day : nil
    @end_date = params[:end_date].present? ? Date.parse(params[:end_date]).end_of_day : nil
    @monthly_breakdown = params[:monthly_breakdown] || false

    if @start_date && @end_date && @start_date > @end_date
      flash[:info] = "Do you really want the Start Date to be after the End Date?"
    end

    @events = filtered_events

    render_balance = ->(event, type) {
      ApplicationController.helpers.render_money(event.send(type, start_date: @start_date, end_date: @end_date))
    }

    render_monthly_revenue = ->(event, year, month) {
      key = Date.new(year, month, 1).strftime("%Y-%m")
      ApplicationController.helpers.render_money(
        @monthly_revenue.dig(event.id, key) || 0
      )
    }

    # Must be wrapped in lambdas
    template = [
      ["ID", ->(e) { e.id }],
      [:organization, ->(e) { e.name }],
      [:current_balance, ->(e) { render_balance.call(e, :balance_v2_cents) }],
      [:total_expenses, ->(e) { render_balance.call(e, :settled_outgoing_balance_cents) }],
      [:total_income, ->(e) { render_balance.call(e, :settled_incoming_balance_cents) }]
    ]

    unless @monthly_breakdown
      template.append([:start_date, ->(_) { @start_date }])
      template.append([:end_date, ->(_) { @end_date }])
    end

    if @monthly_breakdown
      template.concat(
        [
          [:tags, ->(e) { e.event_tags.pluck(:name).join(",") }],
          [:joined, ->(e) { (e.activated_at || e.created_at).strftime("%Y-%m-%d") }],
        ]
      )
      @monthly_revenue =
        begin
          sql_query = CanonicalTransaction.joins(:canonical_event_mapping)
                                          .where("canonical_transactions.amount_cents > ?", 0)
                                          .group("canonical_event_mappings.event_id, date_trunc('month', canonical_transactions.created_at)")
                                          .select("date_trunc('month', canonical_transactions.created_at) AS month,
                               COALESCE(SUM(canonical_transactions.amount_cents), 0) AS revenue,
                               canonical_event_mappings.event_id AS event_id")
                                          .to_sql
          ActiveRecord::Base.connection.exec_query(sql_query).each_with_object({}) do |item, result|
            result[item["event_id"]] ||= {}
            result[item["event_id"]][item["month"].strftime("%Y-%m")] = item["revenue"].to_i
          end
        end
      monthly_revenue_columns = (2018..Date.current.year).flat_map do |year|
        (1..12).take_while { |month| (year == Date.current.year && month <= Date.current.month) || year < Date.current.year }
               .map { |month| ["#{Date::ABBR_MONTHNAMES[month]} #{year} Income", ->(e) { render_monthly_revenue.call(e, year, month) }] }
      end

      template.concat(monthly_revenue_columns.reverse)
    end

    serializer = ->(event) do
      template.to_h.transform_values do |field|
        field.call(event)
      end
    end

    @data = @events.map { |event| serializer.call(event) }
    header_syms = template.transpose.first
    @headers = header_syms.map { |h| h.is_a?(String) ? h : h.to_s.titleize(keep_id_suffix: true) }
    @rows = @data.map { |d| d.values }
    @count = @rows.count

    respond_to do |format|
      format.html do
      end

      filename = "balances_#{Time.now.strftime("%Y_%m_%d %H_%M_%S")}"

      format.csv do
        require "csv"

        csv = Enumerator.new do |y|
          y << SafeCsv::Row.new(header_syms, ["", "Report generated on #{Time.now.in_time_zone('Eastern Time (US & Canada)').strftime("%Y-%m-%d at %l:%M %p %Z")}"], true).to_s
          y << SafeCsv::Row.new(header_syms, @headers, true).to_s

          @rows.each do |row|
            y << SafeCsv::Row.new(header_syms, row).to_s
          end
        end

        stream_file(csv, filename: "#{filename}.csv", type: "text/csv")
      end

      format.json do
        stream_file(@data.to_json, filename: "#{filename}.json", type: "application/json", disposition: "inline")
      end

    end
  end

  def hq_receipts
    @page = params[:page] || 1
    @per = safe_per(20)
    @users = User.where(id: Event.omitted.includes(:users).flat_map(&:users).map(&:id)).page(@page).per(@per).order(created_at: :desc)

  end

  # Searches receipts by filename and the fields extracted from them. The full
  # text (`textual_content`) and card last4 are encrypted, so they can't be
  # matched here.
  def receipts
    @page = params[:page] || 1
    @per = safe_per(50)
    @q = params[:q].presence
    @user_id = params[:user_id].presence
    @start_date, @end_date = filter_date_range

    relation = Receipt.all

    if @user_id
      @user = User.find_by(id: @user_id)
      relation = relation.where(user_id: @user_id)
    end

    relation = relation.where(receipts: { created_at: @start_date.beginning_of_day.. }) if @start_date
    relation = relation.where(receipts: { created_at: ..@end_date.end_of_day }) if @end_date

    if @q
      conditions = [
        "active_storage_blobs.filename ILIKE :pattern",
        "receipts.extracted_merchant_name ILIKE :pattern",
        "receipts.extracted_merchant_url ILIKE :pattern",
        "receipts.extracted_merchant_zip_code ILIKE :pattern",
        "receipts.extracted_invoice_number ILIKE :pattern",
        "receipts.suggested_memo ILIKE :pattern",
      ]

      # "12.34" or "$1,234.50" also matches the extracted amounts.
      amount = @q.delete("$, ")
      cents = (BigDecimal(amount) * 100).to_i if amount.match?(/\A\d{1,7}(\.\d{1,2})?\z/)
      if cents
        conditions << "abs(receipts.extracted_total_amount_cents) = :cents"
        conditions << "abs(receipts.extracted_subtotal_amount_cents) = :cents"
      end

      relation = relation.left_joins(:file_blob).where(conditions.join(" OR "), pattern: "%#{Receipt.sanitize_sql_like(@q)}%", cents:)
    end

    @count = relation.count
    # By id rather than created_at, which isn't indexed on this table.
    @receipts = relation.includes(:user, :receiptable, file_attachment: :blob).order(id: :desc).page(@page).per(@per)
  end

  def account_numbers
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @event_id = params[:event_id].presence
    @account_number_type = params[:account_number_type].presence # default/nil = show all, 1 = deposit only, 2 = spend + deposit

    @event = Event.find_by(id: params[:event_id]) if params[:event_id].present?

    relation = Column::AccountNumber.includes(:event)

    if @event_id
      relation = relation.where(event_id: @event_id)
    end

    if @account_number_type == "1"
      relation = relation.where(deposit_only: true)
    elsif @account_number_type == "2"
      relation = relation.where(deposit_only: false)
    end

    relation = relation.where(account_number: @q) if @q

    @count = relation.count
    @account_numbers = relation.page(@page).per(@per).order("events.id desc")
    # Including deleted organizations, which `includes(:event)` leaves out.
    @events_by_id = Event.with_deleted.where(id: @account_numbers.map(&:event_id)).index_by(&:id) if admin_sidebar_layout?

  end

  def email
    @message = Ahoy::Message.find(params[:message_id])
  end

  def email_html
    @message_id = params[:message_id]

    respond_to do |format|
      format.html { render html: Ahoy::Message.find(@message_id).html_content.html_safe } # rubocop:disable Rails/OutputSafety
    end
  end

  def emails
    @page = params[:page] || 1
    @per = safe_per(100)
    @q = params[:q].presence
    @user_id = params[:user_id]
    @to = params[:to].presence

    messages = Ahoy::Message.all
    messages = messages.where(user: User.find(@user_id)) if @user_id.present?
    messages = messages.where(to: @to) if @to
    messages = messages.search_subject(@q) if @q

    @count = messages.count

    # `reorder` because `search_subject` (pg_search) orders by relevance rank,
    # which would otherwise take precedence over `sent_at`.
    @messages = messages.reorder(sent_at: :desc).page(@page).per(@per)
  end

  def unknown_merchants
    @merchants = Rails.cache.fetch("admin_unknown_merchants", expires_in: 12.hours) do
      RawStripeTransaction.all.group_by { |rst| rst.stripe_transaction["merchant_data"]["network_id"] }.map do |network_id, rsts|
        memos = rsts.map do |rst|
          {
            memo: rst.stripe_transaction["merchant_data"]["name"],
            url: rst.stripe_transaction["merchant_data"]["url"],
            authorization: rst.stripe_authorization_id
          }
        end.uniq { |memo| memo[:memo] }

        memos = memos.map do |memo|
          memo[:occurrences] = memos.count { |m| m[:memo] == memo[:memo] }

          memo
        end.sort_by{ |memo| memo[:occurrences] }

        {
          network_id:,
          memos:,
          total_transactions: rsts.count,
        }
      end.reject { |data| data[:total_transactions] < 30 || YellowPages::Merchant.lookup(network_id: data[:network_id]).in_dataset? }.sort_by { |data| data[:total_transactions] }.reverse
    end
  end

  def merchant_memo_check
    merchants = YellowPages::Merchant.merchants
    # The redesign pages the list, so it only looks up one page's memos.
    merchants = @merchants = Kaminari.paginate_array(merchants.to_a).page(params[:page]).per(safe_per(50)) if admin_sidebar_layout?

    @data = merchants.map do |network_id, merchant|
      {
        yp_name: merchant[:name],
        yp_network_id: network_id,
        memos: RawStripeTransaction
               .where("stripe_transaction->'merchant_data'->>'network_id' = ?", network_id)
               .pluck(Arel.sql("distinct(stripe_transaction->'merchant_data'->'name')"))
      }
    end
  end

  def employees
    @page = params[:page] || 1
    @per = safe_per(20)
    @employees = Employee.all.includes(:event, :entity).page(@page).per(@per).order(
      Arel.sql("aasm_state = 'onboarding' DESC"),
      "employees.created_at desc"
    )
  end

  def employee_payments
    @page = params[:page] || 1
    @per = safe_per(20)
    @payments = Employee::Payment.all.page(@page).per(@per)
  end

  def my_ip
    render json: {
      remote_ip: request.remote_ip,
      ip: request.ip,
      forwarded_for: request.headers["HTTP_X_FORWARDED_FOR"],
      forwarded_port: request.headers["HTTP_X_FORWARDED_PORT"],
      forwarded_proto: request.headers["HTTP_X_FORWARDED_PROTO"],
    }
  end

  def referral_programs
    @referral_programs = Referral::Program.all.order(created_at: :desc).includes(:creator, :links)
  end

  def active_teenagers_leaderboard
    return unless admin_sidebar_layout?

    @leaderboard = User.admin.map { |user| [user, user.managed_active_teenagers_count] }.sort_by { |_, count| -count }
  end

  def new_teenagers_leaderboard
    @link_creators = User.where(id: Referral::Link.select(:creator_id).map(&:creator_id).uniq).includes(:referral_links)
    return unless admin_sidebar_layout?

    @leaderboard = @link_creators.map { |user| [user, user.new_teenagers_from_referrals_count] }.sort_by { |_, count| -count }
  end

  def contracts
    @page = params[:page] || 1
    @per = safe_per(20)
    @q = params[:q].presence
    @type = params[:type].presence
    @status = params[:status].presence
    @service = params[:service].presence

    @contracts = Contract.all.includes(:document, :contractable, parties: :user)
    @contracts = @contracts.where(type: @type) if @type
    @contracts = @contracts.where(aasm_state: @status) if @status
    @contracts = @contracts.where(external_service: @service) if @service
    @contracts = @contracts.search_parties(@q) if @q

    @contracts = @contracts.page(@page).per(@per).order(created_at: :desc)
  end

  private

  # A search opened from outside HCB (e.g. a browser search engine pointed at
  # /admin/users?q=%s&quick=true) wants the record, not the list: when it finds
  # exactly one, go straight to it.
  def redirect_to_sole_quick_result(relation)
    return false unless params[:quick] == "true" && params[:q].present? && request.format.html?

    results = relation.first(2)
    return false unless results.one?

    redirect_to yield(results.first)
    true
  end

  # In the redesign a transaction is mapped from a popover over the ledger (or
  # whichever list opened it), so go back to that list, ready for the next
  # one, instead of leaving it for the full process page. The toast links to
  # that page, since the list (unmapped by default) drops the row. Without the
  # redesign, or when mapping from the process page itself, stay on the process
  # page.
  def redirect_after_mapping(canonical_transaction, error: nil)
    flash[:error] = error if error

    process_path = transaction_admin_path(canonical_transaction)
    list = mapping_popover_origin
    return redirect_to(process_path) if list.nil? || list.path == process_path
    # The open popover lives in the URL, so a failed mapping reopens it.
    return redirect_to(list.to_s) if error

    list.query = Rack::Utils.build_query(Rack::Utils.parse_query(list.query).except("popover")).presence
    event = canonical_transaction.event
    flash[:success] = event ? "Mapped transaction ##{canonical_transaction.id} to #{event.name}." : "Unmapped transaction ##{canonical_transaction.id}."
    # Once mapped, lead to the transaction on the organization's dashboard.
    flash[:success_link] = event ? hcb_code_path(canonical_transaction.local_hcb_code) : process_path
    redirect_to list.to_s
  end

  # The page on this site the request was made from, for admins in the redesign.
  def mapping_popover_origin
    return unless admin_sidebar_layout?

    referrer = url_from(request.referrer)
    URI.parse(referrer) if referrer
  rescue URI::InvalidURIError
    nil
  end

  # The filter bar's date range as Dates, nil where a date was left blank. An
  # unparseable date (a hand-edited URL) drops the whole range.
  def filter_date_range
    [params[:start_date], params[:end_date]].map { |date| Date.strptime(date, "%Y-%m-%d") if date.is_a?(String) && date.present? }
  rescue Date::Error
    flash.now[:error] = "Invalid date."
    [nil, nil]
  end

  def require_admin
    return if admin_signed_in?

    redirect_to transaction_admin_path(params[:id]), flash: { error: "Only admins can map Wise transfers." }
  end

  def returnable_wise_transfers(amount_cents: nil)
    # A refund has nothing to net against until the transfer's debit is mapped.
    debit_mapped = CanonicalPendingTransaction.joins(:canonical_pending_settled_mappings).where.not(wise_transfer_id: nil).select(:wise_transfer_id)
    wise_transfers = WiseTransfer.where(aasm_state: [:deposited, :failed], id: debit_mapped).where.not(usd_amount_cents: nil).includes(:event)
    wise_transfers = wise_transfers.order(Arel.sql("ABS(wise_transfers.usd_amount_cents - #{amount_cents.to_i})")) if amount_cents
    wise_transfers.order(sent_at: :desc, id: :desc)
  end

  def recommended_wise_returns(canonical_transaction)
    amount = canonical_transaction.amount_cents
    wise_id_suffix = WiseTransfer.refunded_wise_id_suffix(canonical_transaction)
    by_amount = WiseTransfer.where(sent_at: 6.months.ago..).where(usd_amount_cents: WiseTransfer.return_amount_range(amount))

    recommended = returnable_wise_transfers(amount_cents: amount)
    if wise_id_suffix
      by_wise_id = WiseTransfer.where("wise_transfers.wise_id LIKE ?", "%#{wise_id_suffix}")
      recommended.merge(by_wise_id.or(by_amount))
                 .reorder(Arel.sql(WiseTransfer.sanitize_sql_array(["CASE WHEN wise_transfers.wise_id LIKE ? THEN 0 ELSE 1 END", "%#{wise_id_suffix}"])))
                 .order(Arel.sql("ABS(wise_transfers.usd_amount_cents - #{amount.to_i})"), sent_at: :desc, id: :desc)
    else
      recommended.merge(by_amount)
    end
  end

  # The page's HcbCodes in one query, for `admin_popover_data_for(record,
  # hcb_codes: @hcb_codes)`. Only the sidebar tables show popovers.
  def admin_popover_hcb_codes(records, &code)
    return {} unless admin_sidebar_layout?

    HcbCode.where(hcb_code: records.map(&code)).index_by(&:hcb_code)
  end

  def cache_event_metric(metric_name, &block)
    @event = Event.friendly.find(params[:id])
    Rails.cache.fetch("admin_event_#{metric_name}_#{@event.id}", expires_in: 5.minutes) do
      block.call
    end
  end

  def filtered_events(events: Event.all)
    @q = params[:q].presence
    @demo_mode = params[:demo_mode].presence || "full" # full accounts only by default
    @engaged = params[:engaged] == "1" # unchecked by default
    @pending = params[:pending] == "0" ? nil : true # checked by default
    @unapproved = params[:unapproved] == "0" ? nil : true # checked by default
    @approved = params[:approved] == "0" ? nil : true # checked by default
    @rejected = params[:rejected] == "0" ? nil : true # checked by default
    @transparent = params[:transparent].presence || "both" # both by default
    @omitted = params[:omitted].presence || "both" # both by default
    @funded = params[:funded].presence || "both" # both by default
    @hidden = params[:hidden].presence || "both" # both by default
    @active = params[:active].presence || "both" # both by default
    @organized_by = params[:organized_by].presence || "anyone"
    @tagged_with = params[:tagged_with].presence || "anything"
    @risk_level = params[:risk_level].presence || "any"
    @point_of_contact_id = params[:point_of_contact_id].presence || "all"
    @point_of_contact = User.find_by(id: @point_of_contact_id) if @point_of_contact_id != "all"
    @plan = params[:plan].presence || "all"
    if params[:country] == 9999.to_s
      @country = 9999
    else
      @country = params[:country].presence || "all"
    end
    @activity_since_date = params[:activity_since]
    @sort_by = params[:sort_by].presence || "date_desc"
    # The values admin/filters/_events shows, so the partial doesn't read the ivars.
    @event_filters = {
      transparent: @transparent, omitted: @omitted, demo_mode: @demo_mode, active: @active, hidden: @hidden,
      funded: @funded, organized_by: @organized_by, country: @country, point_of_contact: @point_of_contact,
      activity_since: @activity_since_date, plan: @plan, tagged_with: @tagged_with, risk_level: @risk_level,
      sort_by: @sort_by, pending: @pending, unapproved: @unapproved, approved: @approved, rejected: @rejected,
      engaged: @engaged,
    }

    relation = events

    # Omit orgs if they were created after the end date
    relation = relation.where("events.created_at <= ?", @end_date) if @end_date
    relation = relation.search_name(@q) if @q
    relation = relation.engaged if @engaged
    relation = relation.transparent if @transparent == "transparent"
    relation = relation.not_transparent if @transparent == "not_transparent"
    relation = relation.omitted if @omitted == "omitted"
    relation = relation.not_omitted if @omitted == "not_omitted"
    relation = relation.hidden if @hidden == "hidden"
    relation = relation.not_hidden if @hidden == "not_hidden"
    relation = relation.active if @active == "active"
    relation = relation.inactive if @hidden == "inactive"
    relation = relation.funded if @funded == "funded"
    relation = relation.not_funded if @funded == "not_funded"
    relation = relation.organized_by_hack_clubbers if @organized_by == "hack_clubbers"
    relation = relation.organized_by_teenagers if @organized_by == "teenagers"
    relation = relation.not_organized_by_teenagers if @organized_by == "adults"
    relation = relation.demo_mode if @demo_mode == "demo"
    relation = relation.not_demo_mode if @demo_mode == "full"
    relation = relation.includes(:event_tags)
    relation = relation.where(event_tags: { id: @tagged_with }) unless @tagged_with == "anything"
    case @risk_level
    when "any"
      # don't filter
    when "unset"
      relation = relation.where(risk_level: nil)
    else
      relation = relation.where(risk_level: @risk_level)
    end
    relation = relation.where(id: events.joins(:canonical_transactions).where("canonical_transactions.date >= ?", @activity_since_date)) if @activity_since_date.present?
    if @plan != "all"
      relation = relation.where(id: events.joins("LEFT JOIN event_plans on event_plans.event_id = events.id")
                                          .where("event_plans.aasm_state = 'active' AND event_plans.type = ?", @plan))
    end
    relation = relation.where(point_of_contact_id: @point_of_contact_id) if @point_of_contact_id != "all"
    if @country == 9999
      relation = relation.where.not(country: "US")
    elsif @country != "all"
      relation = relation.where(country: @country)
    end

    states = []
    states << "pending" if @pending
    states << "unapproved" if @unapproved
    states << "approved" if @approved
    states << "rejected" if @rejected
    relation = relation.where("events.aasm_state in (?)", states)

    # Sorting
    case @sort_by
    when "balance_asc"
      relation = @csv_export ? relation.sort_by(&:balance_v2_cents) : Kaminari.paginate_array(relation.sort_by(&:balance_v2_cents))
    when "balance_desc"
      relation = @csv_export ? relation.sort_by(&:balance_v2_cents).reverse! : Kaminari.paginate_array(relation.sort_by(&:balance_v2_cents).reverse!)
    else # Default sort is "date_desc"
      relation = relation.reorder(Arel.sql("COALESCE(events.activated_at, events.created_at) desc"))
    end
  end

  include StaticPagesHelper # for airtable_info

  def airtable_task_size(task_name)
    info = airtable_info[task_name]

    client = Faraday.new do |c|
      c.response :json
      c.response :raise_error
      c.authorization :Bearer, Credentials.fetch(:AIRTABLE)
    end

    task = client.get("https://api.airtable.com/v0/#{info[:id]}/#{info[:table]}", info[:query]).body["records"]
    task.size
  rescue => e
    Rails.error.report(e)
    TASK_SIZE_UNAVAILABLE
  end

  def pending_identity_vault_verifications_task_size
    client = Faraday.new(request: { open_timeout: 5, timeout: 8 }) do |c|
      c.response :json
      c.response :raise_error
    end

    client.get("https://identity.hackclub.com/api/v1/hcb").body["pending"] || 0
  rescue => e
    Rails.error.report(e)
    TASK_SIZE_UNAVAILABLE
  end

  def hackathons_task_size
    client = Faraday.new(ssl: { verify: false }, request: { open_timeout: 5, timeout: 8 }) do |c|
      c.response :json
      c.response :raise_error
    end

    hackathons = client.get("https://dash.hackathons.hackclub.com/api/v1/stats/hackathons").body

    raise TypeError, "unexpected response: #{hackathons.inspect.truncate(200)}" unless hackathons.is_a?(Hash)

    hackathons.dig("status", "pending", "meta", "count") || 0
  rescue => e
    Rails.error.report(e)
    TASK_SIZE_UNAVAILABLE
  end

  def pending_task(task_name)
    @pending_tasks ||= {}
    @pending_tasks[task_name] ||= begin
      case task_name
      when :pending_hackathons_airtable
        hackathons_task_size
      when :pending_bank_applications_airtable
        airtable_task_size :bank_applications
      when :pending_stickers_airtable
        airtable_task_size :stickers
      when :pending_onepassword_airtable
        airtable_task_size :onepassword
      when :pending_domains_airtable
        airtable_task_size :domains
      when :pending_pvsa_airtable
        airtable_task_size :pvsa
      when :pending_theeventhelper_airtable
        airtable_task_size :theeventhelper
      when :pending_wire_transfers_airtable
        airtable_task_size :wire_transfers
      when :pending_disputed_transactions_airtable
        airtable_task_size :disputed_transactions
      when :pending_feedback_airtable
        airtable_task_size :feedback
      when :pending_google_workspace_waitlist_airtable
        airtable_task_size :google_workspace_waitlist
      when :pending_you_ship_we_ship_airtable
        airtable_task_size :you_ship_we_ship
      when :pending_identity_vault_verifications
        pending_identity_vault_verifications_task_size
      when :emburse_card_requests
        EmburseCardRequest.under_review.size
      when :emburse_transactions
        EmburseTransaction.under_review.size
      when :checks
        # Check.pending.size + Check.unfinished_void.size
        0
      when :ach_transfers
        AchTransfer.pending.size
      when :negative_events
        Event.negatives.size
      when :fee_reimbursements
        FeeReimbursement.unprocessed.size
      when :g_suite_accounts
        GSuiteAccount.under_review.size
      when :transactions
        Transaction.needs_action.size
      when :disbursements
        Disbursement.pending.size
      when :organizer_position_deletion_requests
        OrganizerPositionDeletionRequest.under_review.size
      else
        # failed to get task size
      end
    end

    @pending_tasks[task_name]
  end

  def pending_tasks
    # This method could take upwards of 10 seconds. USE IT SPARINGLY
    pending_task :pending_hackathons_airtable
    pending_task :pending_bank_applications_airtable
    pending_task :pending_stickers_airtable
    pending_task :pending_onepassword_airtable
    pending_task :pending_domains_airtable
    pending_task :pending_pvsa_airtable
    pending_task :pending_theeventhelper_airtable
    pending_task :pending_feedback_airtable
    pending_task :wire_transfers
    pending_task :paypal_transfers
    pending_task :disputed_transactions_airtable
    pending_task :emburse_card_requests
    pending_task :checks
    pending_task :ach_transfers
    pending_task :negative_events
    pending_task :fee_reimbursements
    pending_task :emburse_transactions
    pending_task :g_suite_accounts
    pending_task :transactions
    pending_task :disbursements
    pending_task :organizer_position_deletion_requests

    @pending_tasks
  end

  # Bank identifiers we've actually seen transactions for, for the raw
  # transaction filter and manual-entry form.
  def known_bank_identifiers
    HashedTransaction
      .where.not(unique_bank_identifier: nil)
      .distinct
      .order(unique_bank_identifier: :asc)
      .pluck(:unique_bank_identifier)
  end

end
