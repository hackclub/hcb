# frozen_string_literal: true

class Ledger
  class Query
    class Filters
      TYPES = {
        "ach_transfer"           => { "$eq" => "AchTransfer" },
        "mailed_check"           => { "$in" => ["Check", "IncreaseCheck"] },
        "hcb_transfer"           => { "$in" => ["Disbursement::Outgoing", "Disbursement::Incoming"] },
        "card_charge"            => { "$eq" => "CardCharge" },
        "check_deposit"          => { "$eq" => "CheckDeposit" },
        "donation"               => { "$eq" => "Donation" },
        "invoice"                => { "$eq" => "Invoice" },
        "fiscal_sponsorship_fee" => { "$eq" => "BankFee" },
        "reimbursement"          => { "$eq" => "Reimbursement::ExpensePayout" },
        "wire"                   => { "$eq" => "Wire" },
        "paypal_transfer"        => { "$eq" => "PaypalTransfer" },
        "wise_transfer"          => { "$eq" => "WiseTransfer" }
      }.freeze

      # Zero-amount items are subject to a status allowlist.
      VISIBLE = {
        "$or" => [
          { "amount_cents" => { "$ne" => 0 } },
          { "status" => { "$in" => ["settled", "pending", "reversed"] } }
        ]
      }.freeze

      DATE = /\A\d{4}-\d{2}-\d{2}\z/
      MAX_CENTS = 100_000_000_000

      attr_reader :values

      delegate :any?, :empty?, :keys, to: :values

      def initialize(values)
        raise Ledger::Query::Error.new("Filters must be an object") unless values.is_a?(Hash)

        @values = values.stringify_keys.compact.each { |filter, value| validate!(filter, value) }
      end

      def [](filter)
        values[filter.to_s]
      end

      def merge(changes)
        self.class.new(values.merge(changes.stringify_keys))
      end

      def except(*filters)
        self.class.new(values.except(*filters.map(&:to_s)))
      end

      def as_json(*)
        values
      end

      def to_query(search: nil)
        search_clauses = search.present? ? [{ "memo" => { "$search" => search.to_s } }] : []

        Ledger::Query.new({ "$and" => [*search_clauses, *values.map { |filter, value| clause(filter, value) }, VISIBLE] })
      end

      private

      def validate!(filter, value)
        valid = case filter
                when "tag" then value.is_a?(Integer) && value.positive?
                when "user", "category", "merchant" then value.is_a?(String) && value.present? && value.length <= 255
                when "type" then TYPES.key?(value)
                when "direction" then %w[revenue expenses].include?(value)
                when "missing_receipts" then value == true
                when "start", "end" then value.is_a?(String) && value.match?(DATE) && Date.valid_date?(*value.split("-").map(&:to_i))
                when "minimum_amount", "maximum_amount" then value.is_a?(Integer) && value.between?(0, MAX_CENTS)
                else raise Ledger::Query::Error.new("Unknown filter: #{filter}")
                end

        raise Ledger::Query::Error.new("Invalid #{filter} filter") unless valid
      end

      def clause(filter, value)
        case filter
        when "tag" then { "tag" => { "$eq" => value } }
        when "user" then { "author" => { "$eq" => value } }
        when "category" then { "category" => { "$eq" => value } }
        when "merchant" then { "merchant" => { "$eq" => value } }
        when "type" then { "linked_object_type" => TYPES[value] }
        when "direction" then { "amount_cents" => { (value == "revenue" ? "$gt" : "$lt") => 0 } }
        when "start" then { "datetime" => { "$gte" => value } }
        # Whole-day inclusive end bound, matching the old transactions page
        when "end" then { "datetime" => { "$lt" => Date.iso8601(value).next_day.iso8601 } }
        when "minimum_amount" then { "$or" => [{ "amount_cents" => { "$gte" => value } }, { "amount_cents" => { "$lte" => -value } }] }
        when "maximum_amount" then { "amount_cents" => { "$lte" => value, "$gte" => -value } }
        when "missing_receipts"
          {
            "$and" => [
              { "receipt_count" => { "$eq" => 0 } },
              { "receipt_required" => { "$eq" => true } },
              { "marked_no_or_lost_receipt_at" => { "$eq" => nil } }
            ]
          }
        end
      end

    end

  end

end
