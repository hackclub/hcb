# frozen_string_literal: true

module SetLedgerFilters
  extend ActiveSupport::Concern

  # Params that narrow a ledger. `q` is excluded because the search box renders
  # outside the filter menu; `subledger` because it picks which ledger to show
  # rather than filtering one.
  FILTER_PARAMS = %i[
    tag user type start end minimum_amount maximum_amount
    missing_receipts merchant direction category query
  ].freeze

  included do
    rescue_from Ledger::Query::Error, with: :redirect_to_unfiltered
    helper_method :ledger_filters, :ledger_filters_frame

    private

    def ledger_filters
      @filters
    end

    def ledger_filters_frame
      @use_card_grant_ledgers ? "card_grant_transaction_overview" : "_top"
    end

    # Filtering is what makes a transparent organization expensive to read
    # anonymously: every combination is a separate, uncacheable trip through the
    # transaction engines. Anonymous readers get the unfiltered page.
    #
    # Runs before the filters are resolved, because resolving them is most of the
    # cost.
    def reject_disabled_filters
      @ledger_filters_disabled = !signed_in?
      return unless @ledger_filters_disabled
      return if FILTER_PARAMS.none? { |name| params[name].present? }

      render plain: "Invalid parameters. Please try again", status: :bad_request
    end

    def redirect_to_unfiltered
      redirect_to request.path, flash: { error: "That filter link didn’t work, so we’re showing all transactions." }
    end

    # Accepts what the filter menu's date range picker does (see `#parseDate` in
    # date_range_picker_controller.js): YYYY-MM-DD from year 1000, where a typed
    # month or day can be a single digit. Anything else (a hand-edited URL, say)
    # is ignored rather than raising `Date::Error`. The pattern is checked first
    # because `strptime` ignores trailing characters. Zero-padded so the picker
    # can prefill it.
    def parse_filter_date(value)
      return unless value.is_a?(String) && value.match?(/\A[1-9]\d{3}-\d{1,2}-\d{1,2}\z/)

      Date.strptime(value, "%Y-%m-%d").iso8601
    rescue Date::Error
      nil
    end

    # The `start` or `end` filter. One that's ignored (see `parse_filter_date`)
    # is also taken out of the request's query, which the page's filter links
    # and forms are built from; it would ride along on every later filter.
    def filter_date_param(name)
      date = parse_filter_date(params[name])
      if date.nil?
        params.delete(name)
        request.query_parameters.delete(name)
      end
      date
    end

    def set_ledger_filters
      # The search query name was historically `search`. It has since been renamed
      # to `q`. This following line retains backwards compatibility.
      params[:q] ||= params[:search]

      reject_disabled_filters
      return if performed?

      @filters = parse_ledger_filters
      return redirect_to_unfiltered unless @filters

      @ledger = @event.ledger
      @ledgers = if @use_card_grant_ledgers
                   Ledger.where(card_grant: @event.card_grants)
                 else
                   [@ledger]
                 end

      @users = @event.ledger_users(ledgers: @ledgers).with_attached_profile_picture

      @tag = @event.tags.find_by(id: @filters[:tag]) if @filters[:tag]
      @user = @users.find_by(slug: @filters[:user]) if @filters[:user]
      @category = TransactionCategory.find_by(slug: @filters[:category]) if @filters[:category]
      @filters = @filters.except(*{ tag: @tag, user: @user, category: @category }.filter_map { |filter, record| filter if record.nil? })

      @type = @filters[:type]
      @direction = @filters[:direction]
      @missing_receipts = @filters[:missing_receipts]
      @merchant = @filters[:merchant]
      @start_date = @filters[:start]
      @end_date = @filters[:end]
      @minimum_amount = @filters[:minimum_amount]&.then { |cents| Money.new(cents) }
      @maximum_amount = @filters[:maximum_amount]&.then { |cents| Money.new(cents) }

      @merchant_name = @event.merchant_name(@merchant) || "Merchant #{@merchant}" if @merchant
    end

    def parse_ledger_filters
      Ledger::Query::Filters.parse(JSON.parse(params[:query].to_s.presence || "{}")).merge(separate_filter_params)
    rescue JSON::ParserError, Ledger::Query::Error
      nil
    end

    def separate_filter_params
      params.to_unsafe_h.slice(*(FILTER_PARAMS - [:query])).to_h do |filter, value|
        value = value.presence
        value = case filter
                when "tag" then value && @event.tags.find_by(label: value)&.id
                when "start", "end" then filter_date_param(filter)
                when "minimum_amount", "maximum_amount" then value && to_cents(value)
                when "missing_receipts" then value && true
                else value
                end

        [filter, value]
      end
    end

    def to_cents(amount)
      dollars = Float(amount, exception: false)
      dollars&.finite? ? (dollars * 100).round : amount
    end

    def ledger_query
      @filters.to_query(search: params[:q])
    end

  end

end
