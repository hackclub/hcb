# frozen_string_literal: true

module SetLedgerFilters
  extend ActiveSupport::Concern

  # Params that narrow a ledger. `q` is excluded because the search box renders
  # outside the filter menu; `subledger` because it picks which ledger to show
  # rather than filtering one.
  FILTER_PARAMS = %i[
    tag user type start end minimum_amount maximum_amount
    missing_receipts merchant direction category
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

      render plain: "Invalid parameters. Please try again", status: :bad_request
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

      @ledger = @event.ledger
      @ledgers = if @use_card_grant_ledgers
                   Ledger.where(card_grant: @event.card_grants)
                 else
                   [@ledger]
                 end

      if @ledger_filters_disabled
        @users = User.none
        return
      end

      if params[:tag].present?
        @tag = Tag.find_by(event_id: @event.id, label: params[:tag])
      end

      @type = params[:type].presence
      @start_date = filter_date_param(:start)
      @end_date = filter_date_param(:end)
      @minimum_amount = params[:minimum_amount].presence ? Money.from_amount(params[:minimum_amount].to_f) : nil
      @maximum_amount = params[:maximum_amount].presence ? Money.from_amount(params[:maximum_amount].to_f) : nil
      @missing_receipts = params[:missing_receipts].present?
      @merchant = params[:merchant].presence
      @direction = params[:direction].presence
      @category = TransactionCategory.find_by(slug: params[:category]) if params[:category].present?

      author_ids = Ledger::Item
                   .where(id: Ledger::Mapping.where(ledger: @ledgers).select(:ledger_item_id))
                   .where.not(author_id: nil)
                   .distinct
                   .select(:author_id)
      organizer_ids = @event.users.select(:id)
      @users = User.where("users.id IN (#{author_ids.to_sql} UNION #{organizer_ids.to_sql})")
                   .with_attached_profile_picture
                   .order(Arel.sql("CONCAT(preferred_name, full_name) ASC"))

      @user = @users.friendly.find(params[:user], allow_nil: true) if params[:user].present?

      if @merchant
        event_card_charge_ids = Ledger::Item
                                .where(id: Ledger::Mapping.where(ledger: @ledgers).select(:ledger_item_id), linked_object_type: "CardCharge")
                                .select(:linked_object_id)
        @merchant_name =
          YellowPages::Merchant.lookup(network_id: @merchant).name.presence ||
          CardCharge.where(merchant_network_id: @merchant, id: event_card_charge_ids).first&.merchant_data&.dig("name").presence ||
          "Merchant #{@merchant}"
      end
    end

    def ledger_query
      query = []

      query << { memo: { "$search": params[:q] } } if params[:q].present?

      if @direction.present? || @minimum_amount.present? || @maximum_amount.present?
        if @direction == "revenue"
          query << { amount_cents: { "$gt": 0 } }
        elsif @direction == "expenses"
          query << { amount_cents: { "$lt": 0 } }
        end

        if @minimum_amount.present?
          query << { "$or": [{ amount_cents: { "$gte": @minimum_amount.cents } }, { amount_cents: { "$lte": -@minimum_amount.cents } }] }
        end

        if @maximum_amount.present?
          # Multiple operators on one field are AND-combined: |amount| <= max
          query << { amount_cents: { "$lte": @maximum_amount.cents, "$gte": -@maximum_amount.cents } }
        end
      end

      if @missing_receipts
        query << { receipt_count: { "$eq": 0 } }
        query << { receipt_required: { "$eq": true } }
        query << { marked_no_or_lost_receipt_at: { "$eq": nil } }
      end

      query << { datetime: { "$gte": @start_date.to_date } } if @start_date.present?
      # Whole-day inclusive end bound, matching the old transactions page
      query << { datetime: { "$lt": @end_date.to_date.next_day } } if @end_date.present?

      query << { author: { "$eq": @user&.slug || params[:user] } } if params[:user].present?

      query << { tag: { "$eq": @tag.id } } if @tag.present?
      query << { category: { "$eq": @category.slug } } if @category.present?
      query << { merchant: { "$eq": @merchant } } if @merchant.present?

      query << { linked_object_type: TYPE_PREDICATES[@type] } if @type.present?

      query << VISIBLE
      Ledger::Query.new({ "$and": query })
    end

  end

end
