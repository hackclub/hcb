# frozen_string_literal: true

module BreakdownEngine
  class MoneyFlow
    LABELS_BY_TYPE = {
      "Invoice"                      => "Invoices",
      "Donation"                     => "Donations",
      "AchTransfer"                  => "ACH transfers",
      "Wire"                         => "Wires",
      "PaypalTransfer"               => "PayPal transfers",
      "WiseTransfer"                 => "Wise transfers",
      "Check"                        => "Checks",
      "IncreaseCheck"                => "Checks",
      "CheckDeposit"                 => "Check deposits",
      "CardCharge"                   => "Card refunds",
      "Disbursement::Outgoing"       => "Transfers out",
      "Disbursement::Incoming"       => "Transfers in",
      "StripeServiceFee"             => "Stripe fees",
      "BankFee"                      => "HCB fees",
      "FeeReimbursementGroup"        => "Stripe fees",
      "FeeRevenue"                   => "Fee revenue",
      "Reimbursement::ExpensePayout" => "Reimbursements",
      "Reimbursement::PayoutHolding" => "Reimbursements",
    }.freeze

    UNCATEGORIZED = "Uncategorized"
    BALANCE = "Balance"
    MAX_NODES = 8
    MIN_SHARE = 0.03

    # The category of a ledger item is the one on its settled transactions,
    # falling back to its pending ones (a user may have recategorized the
    # settled transaction since it settled). One row per item, so joining it
    # never duplicates an item's amount.
    CATEGORY_SLUG_SQL = <<~SQL.squish
      SELECT slug
      FROM (
        SELECT transaction_categories.slug, 1 AS priority
        FROM canonical_transactions
        INNER JOIN transaction_category_mappings
          ON transaction_category_mappings.categorizable_type = 'CanonicalTransaction'
          AND transaction_category_mappings.categorizable_id = canonical_transactions.id
        INNER JOIN transaction_categories ON transaction_categories.id = transaction_category_mappings.transaction_category_id
        WHERE canonical_transactions.ledger_item_id = ledger_items.id
        UNION ALL
        SELECT transaction_categories.slug, 2 AS priority
        FROM canonical_pending_transactions
        INNER JOIN transaction_category_mappings
          ON transaction_category_mappings.categorizable_type = 'CanonicalPendingTransaction'
          AND transaction_category_mappings.categorizable_id = canonical_pending_transactions.id
        INNER JOIN transaction_categories ON transaction_categories.id = transaction_category_mappings.transaction_category_id
        WHERE canonical_pending_transactions.ledger_item_id = ledger_items.id
      ) categories
      ORDER BY priority
      LIMIT 1
    SQL

    def initialize(event, start_date: nil, end_date: Time.current)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    # Money in is broken down by what it came from (the linked object type),
    # money out by what it was spent on (the transaction category). Each side
    # sums every item flowing that way, so the two sides add up to the money
    # in and money out totals shown above the chart.
    def run
      cents_by_source = Hash.new(0)
      income_totals.each do |linked_object_type, amount_cents|
        cents_by_source[LABELS_BY_TYPE.fetch(linked_object_type, "Other")] += amount_cents
      end
      income = consolidate(cents_by_source, other_label: "Other income")

      cents_by_category = Hash.new(0)
      expense_totals.each do |slug, amount_cents|
        label = slug.present? ? TransactionCategory::Definition::ALL.fetch(slug).label : UNCATEGORIZED
        cents_by_category[label] += amount_cents.abs
      end
      expenses = consolidate(cents_by_category, other_label: "Other spending")

      totals = gross_totals

      return { nodes: [], links: [], **totals } if income.empty? && expenses.empty?

      difference = income.values.sum - expenses.values.sum
      income[BALANCE] = -difference if difference.negative?
      expenses[BALANCE] = difference if difference.positive?

      build_graph(income, expenses).merge(totals)
    end

    private

    def items(*conditions)
      Ledger::Query.new({
                          "$and": [
                            ({ datetime: { "$gte": @start_date.to_date } } if @start_date.present?),
                            ({ datetime: { "$lt": @end_date.to_date.next_day } } if @end_date.present?),
                            *conditions
                          ].compact
                        }).execute(ledgers: [@event.ledger]).unscope(:order)
    end

    def money_in
      items.where("ledger_items.amount_cents > 0")
    end

    def money_out
      items.where("ledger_items.amount_cents < 0")
    end

    def gross_totals
      { money_in_cents: money_in.sum(:amount_cents), money_out_cents: -money_out.sum(:amount_cents) }
    end

    def income_totals
      money_in.group(:linked_object_type).sum(:amount_cents)
    end

    def expense_totals
      money_out
        .joins("LEFT JOIN LATERAL (#{CATEGORY_SLUG_SQL}) item_category ON true")
        .group("item_category.slug")
        .sum(:amount_cents)
    end

    def build_graph(income, expenses)
      nodes = []
      links = []
      add_node = lambda do |name, kind|
        nodes << { name:, kind: }
        nodes.size - 1
      end
      add_link = ->(source, target, cents) { links << { source:, target:, value: cents / 100.0 } }

      income_indexes = income.map { |name, cents| [add_node.call(name, name == BALANCE ? "balance" : "income"), cents] }
      hub = add_node.call(@event.name, "hub")
      income_indexes.each { |index, cents| add_link.call(index, hub, cents) }

      expenses.each do |name, cents|
        add_link.call(hub, add_node.call(name, name == BALANCE ? "balance" : "expense"), cents)
      end

      { nodes:, links: }
    end

    # Largest first, with the small ones folded into one "Other" node. Items
    # without a linked object are labelled "Other" and always folded.
    def consolidate(cents_by_label, other_label:)
      total = cents_by_label.values.sum
      sorted = cents_by_label.sort_by { |label, cents| [label == "Other" ? 1 : 0, -cents] }

      kept, folded = sorted.partition.with_index do |(label, cents), i|
        label != "Other" && i < MAX_NODES - 1 && cents >= total * MIN_SHARE
      end

      result = kept.to_h
      other_cents = folded.sum { |_, cents| cents }
      result[other_label] = other_cents if other_cents.positive?
      result
    end

  end
end
