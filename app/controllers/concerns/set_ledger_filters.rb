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

  # One entry per `Ledger::Item::LINKED_OBJECT_TYPES` value, keyed by the
  # `type` param the filter menu links to. Keep the two in sync: a linked
  # object type with no entry here can't be filtered for, and an unknown
  # `type` param filters nothing (see `set_ledger_filters`).
  TYPE_PREDICATES = {
    "ach_transfer"                 => { "$eq": "AchTransfer" },
    # Raw bank transactions have no linked object. `nil` compiles to IS NULL.
    "bank_account_transaction"     => { "$eq": nil },
    "card_charge"                  => { "$eq": "CardCharge" },
    "check_deposit"                => { "$eq": "CheckDeposit" },
    "donation"                     => { "$eq": "Donation" },
    "fee_revenue"                  => { "$eq": "FeeRevenue" },
    "fiscal_sponsorship_fee"       => { "$eq": "BankFee" },
    "hcb_transfer"                 => { "$in": ["Disbursement::Outgoing", "Disbursement::Incoming"] },
    "invoice"                      => { "$eq": "Invoice" },
    "mailed_check"                 => { "$in": ["Check", "IncreaseCheck"] },
    "paypal_transfer"              => { "$eq": "PaypalTransfer" },
    "reimbursement"                => { "$eq": "Reimbursement::ExpensePayout" },
    "reimbursement_payout_holding" => { "$eq": "Reimbursement::PayoutHolding" },
    "stripe_fee_reimbursement"     => { "$eq": "FeeReimbursementGroup" },
    "stripe_service_fee"           => { "$eq": "StripeServiceFee" },
    "wire"                         => { "$eq": "Wire" },
    "wise_transfer"                => { "$eq": "WiseTransfer" }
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

    def set_ledger_filters
      # The search query name was historically `search`. It has since been renamed
      # to `q`. This following line retains backwards compatibility.
      params[:q] ||= params[:search]

      reject_disabled_filters
      return if performed?

      if params[:tag]
        @tag = Tag.find_by(event_id: @event.id, label: params[:tag])
      end

      # An unknown type filters nothing. Looking it up in TYPE_PREDICATES anyway
      # would give `linked_object_type: nil`, i.e. the bank account transaction
      # filter.
      @type = params[:type].presence_in(TYPE_PREDICATES.keys)
      @start_date = params[:start].presence
      @end_date = params[:end].presence
      @minimum_amount = params[:minimum_amount].presence ? Money.from_amount(params[:minimum_amount].to_f) : nil
      @maximum_amount = params[:maximum_amount].presence ? Money.from_amount(params[:maximum_amount].to_f) : nil
      @missing_receipts = params[:missing_receipts].present?
      @merchant = params[:merchant].presence
      @direction = params[:direction].presence
      @category = TransactionCategory.find_by(slug: params[:category])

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

      @user = @users.friendly.find(params[:user], allow_nil: true) if params[:user]

      if @merchant
        merchant = @event.merchants.find { |merchant| merchant[:id] == @merchant }

        @merchant_name = merchant.present? ? merchant[:name] : "Merchant #{@merchant}"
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
