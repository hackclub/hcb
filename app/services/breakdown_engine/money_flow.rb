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
      "FeeReimbursementGroup"        => "Stripe fee reimbursements",
      "FeeRevenue"                   => "Fee revenue",
      "Reimbursement::ExpensePayout" => "Reimbursements",
      "Reimbursement::PayoutHolding" => "Reimbursements",
    }.freeze

    UNCATEGORIZED = "Uncategorized"
    INTERNAL_TRANSFER_SLUG = "internal-transfer"
    NET_INCOME = "Net income"
    # Breaking more sources and categories out keeps each "Other" node's
    # breakdown short enough to read in its tooltip
    MAX_NODES = 12
    MIN_SHARE = 0.01

    def initialize(event, start_date: nil, end_date: Time.current)
      @event = event
      @start_date = start_date
      @end_date = end_date
      # What each "Other" node folded, by node name, for its tooltip
      @breakdowns = {}
    end

    # Money in is broken down by what it came from (the linked object type),
    # money out by what it was spent on (the transaction category). Each side
    # sums every item flowing that way, so the two sides add up to the money
    # in and money out totals shown above the chart.
    #
    # Only the timeframe's items are counted, so there's no node for the
    # balance the organization started with: when spending is higher, the
    # expense side is simply taller. When income is higher, what's left over
    # goes on the right as net income.
    def run
      cents_by_source = Hash.new(0)
      income_totals.each do |linked_object_type, amount_cents|
        cents_by_source[LABELS_BY_TYPE.fetch(linked_object_type, "Other")] += amount_cents
      end
      income = consolidate(cents_by_source, other_label: "Other income")

      expenses = consolidate(expenses_by_category, other_label: "Other spending")

      totals = { money_in_cents:, money_out_cents: }

      return { nodes: [], links: [], **totals } if income.empty? && expenses.empty?

      net_income = income.values.sum - expenses.values.sum
      expenses[NET_INCOME] = net_income if net_income.positive?

      build_graph(income, expenses, internal_transfer_destinations(expenses)).merge(totals)
    end

    # Money out in cents, by transaction category label
    def expenses_by_category
      expense_totals.each_with_object(Hash.new(0)) do |(slug, amount_cents), cents_by_category|
        label = slug.present? ? TransactionCategory::Definition::ALL.fetch(slug).label : UNCATEGORIZED
        cents_by_category[label] += amount_cents
      end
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

    def money_out(*conditions)
      items(*conditions).where("ledger_items.amount_cents < 0")
    end

    def money_in_cents
      @money_in_cents ||= income_totals.values.sum
    end

    def money_out_cents
      @money_out_cents ||= -money_out.sum(:amount_cents)
    end

    def income_totals
      @income_totals ||= money_in.group(:linked_object_type).sum(:amount_cents)
    end

    # Matches the ledger page's category filter, so this breakdown shows the
    # same items each filter does. An item matches a category on either its
    # settled or its pending transactions, so one whose two transactions
    # disagree counts under both; UNION counts it once per category however
    # many of its transactions carry it. Whatever the categories don't account
    # for is uncategorized.
    def expense_totals
      item_ids = money_out.select(:id)
      settled = CanonicalTransaction.joins(:category).where(ledger_item_id: item_ids).select(:ledger_item_id, "transaction_categories.slug")
      pending = CanonicalPendingTransaction.joins(:category).where(ledger_item_id: item_ids).select(:ledger_item_id, "transaction_categories.slug")

      categorized = money_out
                    .joins("INNER JOIN (#{settled.to_sql} UNION #{pending.to_sql}) item_categories ON item_categories.ledger_item_id = ledger_items.id")
                    .group("item_categories.slug")
                    .sum(:amount_cents)
                    .transform_values(&:-@)
                    .select { |_, cents| cents.positive? }

      uncategorized = money_out_cents - categorized.values.sum
      categorized[nil] = uncategorized if uncategorized.positive?
      categorized
    end

    # Where the money in the internal transfer category went, by destination
    # organization, for a further level to the right of that category. Empty
    # when the category doesn't have a node of its own.
    #
    # A destination is only named if it's transparent. The rest, along with
    # items in the category that aren't transfers to another organization, go
    # under Other organizations without being listed.
    def internal_transfer_destinations(expenses)
      label = TransactionCategory::Definition::ALL.fetch(INTERNAL_TRANSFER_SLUG).label
      total_cents = expenses[label]
      return {} unless total_cents

      # The same rule as the `Event.transparent` scope, without hidden ones
      shown_name = Arel.sql("CASE WHEN events.is_public AND NOT events.demo_mode AND events.aasm_state = 'approved' AND events.hidden_at IS NULL THEN events.name END")

      cents_by_destination = Hash.new(0)
      money_out({ category: INTERNAL_TRANSFER_SLUG })
        .where(linked_object_type: "Disbursement::Outgoing")
        .joins("INNER JOIN disbursements ON disbursements.id = ledger_items.linked_object_id")
        .joins("INNER JOIN events ON events.id = disbursements.event_id")
        .group(shown_name)
        .sum("ledger_items.amount_cents")
        .each { |name, amount_cents| cents_by_destination[name || "Other"] -= amount_cents }

      # Whatever isn't a named destination, so the level adds up to the category
      named_cents = cents_by_destination.except("Other").values.sum
      cents_by_destination.delete("Other")
      cents_by_destination["Other"] = total_cents - named_cents if total_cents > named_cents

      { label => consolidate(cents_by_destination, other_label: "Other organizations") }
    end

    def build_graph(income, expenses, destinations_by_expense = {})
      nodes = []
      links = []
      add_node = lambda do |name, kind|
        nodes << { name:, kind:, breakdown: @breakdowns[name] }.compact
        nodes.size - 1
      end
      add_link = ->(source, target, cents) { links << { source:, target:, value: cents / 100.0 } }

      income_indexes = income.map { |name, cents| [add_node.call(name, "income"), cents] }
      hub = add_node.call(@event.name, "hub")
      income_indexes.each { |index, cents| add_link.call(index, hub, cents) }

      expenses.each do |name, cents|
        expense = add_node.call(name, name == NET_INCOME ? "net_income" : "expense")
        add_link.call(hub, expense, cents)

        destinations_by_expense.fetch(name, {}).each do |destination, destination_cents|
          add_link.call(expense, add_node.call(destination, "destination"), destination_cents)
        end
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

      # An "Other" node hiding a single named thing says less than its name would
      if folded.one? && folded.first.first != "Other"
        kept += folded
        folded = []
      end

      result = kept.to_h
      other_cents = folded.sum { |_, cents| cents }
      if other_cents.positive?
        result[other_label] = other_cents
        @breakdowns[other_label] = folded.map { |label, cents| { name: label, value: cents / 100.0 } } unless folded.all? { |label, _| label == "Other" }
      end
      result
    end

  end
end
