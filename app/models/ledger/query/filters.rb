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

      NAMES = %w[tag user category merchant type direction start end minimum_amount maximum_amount missing_receipts].freeze

      attr_reader :values, :query

      delegate :keys, to: :values

      def self.parse(query)
        raise Ledger::Query::Error.new("Query must be an object") unless query.is_a?(Hash)

        values = clauses(query).each_with_object({}) do |clause, recognized|
          filter, value = recognize(clause)
          recognized[filter] = value if filter
        end

        new(values, query:)
      end

      def self.clauses(query)
        query.keys == ["$and"] && query["$and"].is_a?(Array) ? query["$and"] : [query]
      end

      def self.clause(filter, value)
        validate!(filter, value)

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

      def initialize(values, query: nil)
        raise Ledger::Query::Error.new("Filters must be an object") unless values.is_a?(Hash)

        @values = values.stringify_keys.compact
        @query = query || { "$and" => @values.map { |filter, value| self.class.clause(filter, value) } }
      end

      def [](filter)
        values[filter.to_s]
      end

      def any?
        query.present? && query != { "$and" => [] }
      end

      def empty?
        !any?
      end

      def custom?
        any? && self.class.clauses(query).size > values.size
      end

      def merge(changes)
        return self if changes.empty?

        self.class.new(values.merge(changes.stringify_keys))
      end

      def except(*filters)
        filters = filters.map(&:to_s) & values.keys
        return self if filters.empty?

        self.class.new(values.except(*filters))
      end

      def as_json(*)
        query
      end

      def to_query(search: nil)
        search_clauses = search.present? ? [{ "memo" => { "$search" => search.to_s } }] : []

        Ledger::Query.new({ "$and" => [*search_clauses, query, VISIBLE] })
      end

      def self.recognize(clause)
        return unless clause.is_a?(Hash)

        NAMES.each do |filter|
          value = value_of(filter, clause)
          return [filter, value] if !value.nil? && clause(filter, value) == clause
        rescue Ledger::Query::Error, Date::Error, TypeError
          next
        end

        nil
      end
      private_class_method :recognize

      def self.value_of(filter, clause)
        case filter
        when "tag" then clause.dig("tag", "$eq")
        when "user" then clause.dig("author", "$eq")
        when "category", "merchant" then clause.dig(filter, "$eq")
        when "type" then TYPES.key(clause["linked_object_type"])
        when "direction" then clause.dig("amount_cents", "$gt") ? "revenue" : "expenses"
        when "start" then clause.dig("datetime", "$gte")
        when "end" then Date.iso8601(clause.dig("datetime", "$lt").to_s).prev_day.iso8601
        when "minimum_amount" then clause.dig("$or", 0, "amount_cents", "$gte")
        when "maximum_amount" then clause.dig("amount_cents", "$lte")
        when "missing_receipts" then true
        end
      end
      private_class_method :value_of

      def self.validate!(filter, value)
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
      private_class_method :validate!

    end

  end

end
