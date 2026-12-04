# frozen_string_literal: true

module SetLedgerFilters
  extend ActiveSupport::Concern

  # Params that narrow a ledger. `q` is excluded because the search box renders
  # outside the filter menu; `subledger` because it picks which ledger to show
  # rather than filtering one.
  FILTER_PARAMS = %i[
    tag user type start end minimum_amount maximum_amount
    missing_receipts merchant direction category filters
  ].freeze

  FILTER_TYPES = %w[
    ach_transfer card_charge check_deposit donation fiscal_sponsorship_fee hcb_transfer
    invoice mailed_check paypal_transfer refund reimbursement wire wise_transfer
  ].freeze

  TYPE_PREDICATES = {
    "ach_transfer"           => { "$eq": "AchTransfer" },
    "mailed_check"           => { "$in": ["Check", "IncreaseCheck"] },
    "hcb_transfer"           => { "$in": ["Disbursement::Outgoing", "Disbursement::Incoming"] },
    "card_charge"            => { "$eq": "CardCharge" },
    "check_deposit"          => { "$eq": "CheckDeposit" },
    "donation"               => { "$eq": "Donation" },
    "invoice"                => { "$eq": "Invoice" },
    "fiscal_sponsorship_fee" => { "$eq": "BankFee" },
    "reimbursement"          => { "$eq": "Reimbursement::ExpensePayout" },
    "wire"                   => { "$eq": "Wire" },
    "paypal_transfer"        => { "$eq": "PaypalTransfer" },
    "wise_transfer"          => { "$eq": "WiseTransfer" }
  }.freeze

  # Zero-amount items are subject to a status allowlist.
  VISIBLE = {
    "$or": [
      { amount_cents: { "$ne": 0 } },
      { status: { "$in": ["settled", "pending", "reversed"] } }
    ]
  }.freeze

  included do
    rescue_from Ledger::Query::Error, with: :render_invalid_filters
    helper_method :ledger_filter_applied?

    private

    # Filtering is what makes a transparent organization expensive to read
    # anonymously: every combination is a separate, uncacheable trip through the
    # transaction engines. Anonymous readers get the unfiltered page.
    #
    # Runs before the filters are resolved, because resolving them is most of the
    # cost: `Event#merchants` alone loads every transaction for the organization.
    def reject_disabled_filters
      @ledger_filters_disabled = !signed_in?
      return unless @ledger_filters_disabled
      return if FILTER_PARAMS.none? { |name| params[name].present? }

      render_invalid_filters
    end

    def render_invalid_filters
      render plain: "Invalid parameters. Please try again", status: :bad_request
    end

    def set_ledger_filters
      # The search query name was historically `search`. It has since been renamed
      # to `q`. This following line retains backwards compatibility.
      params[:q] ||= params[:search]

      reject_disabled_filters
      return if performed?

      @filters = parse_ledger_filters
      return render_invalid_filters unless @filters

      @ledger = @event.ledger
      @ledgers = if @use_card_grant_ledgers
                   Ledger.where(card_grant: @event.card_grants)
                 else
                   [@ledger]
                 end

      author_ids = Ledger::Item
                   .where(id: Ledger::Mapping.where(ledger: @ledgers).select(:ledger_item_id))
                   .where.not(author_id: nil)
                   .distinct
                   .select(:author_id)
      organizer_ids = @event.users.select(:id)
      @users = User.where("users.id IN (#{author_ids.to_sql} UNION #{organizer_ids.to_sql})")
                   .with_attached_profile_picture
                   .order(Arel.sql("CONCAT(preferred_name, full_name) ASC"))

      @tag = @event.tags.find { |tag| ledger_filter_applied?(:tag, tag) }
      @user = @users.find { |user| ledger_filter_applied?(:user, user) }
      @type = FILTER_TYPES.find { |type| ledger_filter_applied?(:type, type) }
      @direction = %w[revenue expenses].find { |direction| ledger_filter_applied?(:direction, direction) }
      @category = TransactionCategory.all.find { |category| ledger_filter_applied?(:category, category) }
      @missing_receipts = ledger_filter_applied?(:missing_receipts, true)
      @merchant = ledger_filter_value("merchant", "merchant", "$eq")
      @start_date = ledger_filter_date("start", "datetime", "$gte")
      @end_date = ledger_filter_date("end", "datetime", "$lt")&.prev_day
      @minimum_amount = ledger_filter_money("minimum_amount", "$or", 0, "amount_cents", "$gte")
      @maximum_amount = ledger_filter_money("maximum_amount", "amount_cents", "$lte")

      if @merchant
        merchant = @event.merchants.find { |merchant| merchant[:id] == @merchant }

        @merchant_name = merchant.present? ? merchant[:name] : "Merchant #{@merchant}"
      end
    end

    def parse_ledger_filters
      return {} if params[:filters].blank?

      filters = JSON.parse(Base64.urlsafe_decode64(params[:filters].to_s).force_encoding(Encoding::UTF_8))
      filters if filters.is_a?(Hash) && filters.values.all?(Hash)
    rescue ArgumentError, JSON::ParserError
      nil
    end

    def ledger_filter_applied?(filter, value)
      @filters[filter.to_s] == helpers.ledger_filter_clause(filter, value)
    end

    def ledger_filter_value(*path)
      @filters.dig(*path)
    rescue TypeError
      nil
    end

    def ledger_filter_date(*path)
      Date.iso8601(ledger_filter_value(*path).to_s)
    rescue Date::Error
      nil
    end

    def ledger_filter_money(*path)
      cents = ledger_filter_value(*path)
      Money.new(cents) if cents.is_a?(Integer)
    end

    def ledger_query
      search = params[:q].present? ? [{ memo: { "$search": params[:q] } }] : []

      Ledger::Query.new({ "$and": [*search, *@filters.values, VISIBLE] })
    end

  end

end
