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

      attr_reader :clauses

      delegate :any?, :empty?, :keys, to: :clauses

      def self.from_values(values)
        new(values.stringify_keys.compact.to_h { |filter, value| [filter, clause(filter, value)] })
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

      def initialize(clauses)
        raise Ledger::Query::Error.new("Filters must be an object") unless clauses.is_a?(Hash)

        @clauses = clauses.stringify_keys.compact.each do |filter, clause|
          raise Ledger::Query::Error.new("Unknown filter: #{filter}") unless NAMES.include?(filter)
          raise Ledger::Query::Error.new("Invalid #{filter} filter") unless clause.is_a?(Hash)
        end
      end

      def [](filter)
        filter = filter.to_s
        clause = clauses[filter]
        value = clause && value_of(filter, clause)
        value if !value.nil? && self.class.clause(filter, value) == clause
      rescue Ledger::Query::Error, Date::Error, TypeError
        nil
      end

      def merge(changes)
        self.class.new(clauses.merge(changes.to_h { |filter, value| [filter.to_s, value.nil? ? nil : self.class.clause(filter.to_s, value)] }))
      end

      def except(*filters)
        self.class.new(clauses.except(*filters.map(&:to_s)))
      end

      def as_json(*)
        clauses
      end

      def to_query(search: nil)
        search_clauses = search.present? ? [{ "memo" => { "$search" => search.to_s } }] : []

        Ledger::Query.new({ "$and" => [*search_clauses, *clauses.values, VISIBLE] })
      end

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

      private

      def value_of(filter, clause)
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

    end

  end

end
