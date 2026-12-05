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
      "Disbursement::Outgoing"       => "HCB transfers out",
      "Disbursement::Incoming"       => "HCB transfers in",
      "StripeServiceFee"             => "Stripe fees",
      "BankFee"                      => "HCB fees",
      "FeeReimbursementGroup"        => "Stripe fees",
      "FeeRevenue"                   => "Fee revenue",
      "Reimbursement::ExpensePayout" => "Reimbursements",
      "Reimbursement::PayoutHolding" => "Reimbursements",
    }.freeze

    GUSTO = "Gusto"
    CONTRACTOR_PAYMENT = "Employee::Payment"
    UNLINKED = "Unlinked"
    PAYROLL_LABELS = {
      GUSTO              => "Gusto payroll",
      CONTRACTOR_PAYMENT => "Contractor payments",
    }.freeze
    UNLINKED_INCOME = "Bank deposits"
    UNLINKED_SPENDING = "Direct debits"
    INCOME_LABELS = {
      UNLINKED      => UNLINKED_INCOME,
      "Stripe fees" => "Stripe fee reimbursements",
    }.freeze

    EXPENSE_GROUPS = {
      "Payroll"   => PAYROLL_LABELS.values,
      "Transfers" => ["ACH transfers", "Wires", "PayPal transfers", "Wise transfers", "Checks", "HCB transfers out", "Reimbursements"],
      "Fees"      => ["HCB fees", "Stripe fees"],
    }.freeze
    CARD_GROUP = "Card spending"
    BALANCE = "Balance"
    MAX_NODES = 8
    MIN_SHARE = 0.03

    def initialize(event, start_date: nil, end_date: Time.current)
      @event = event
      @start_date = start_date
      @end_date = end_date
      @breakdowns = {}
    end

    def run
      net_cents_by_label = Hash.new(0)
      non_card_totals.each do |flow_type, amount_cents|
        label = LABELS_BY_TYPE[flow_type] || PAYROLL_LABELS[flow_type] || (flow_type == UNLINKED ? UNLINKED : "Other")
        net_cents_by_label[label] += amount_cents
      end

      net_cents_by_card_category = Hash.new(0)
      card_totals.each do |merchant_category, amount_cents|
        label = merchant_category.present? ? BreakdownEngine::Categorizer.new(merchant_category).run.humanize : "Uncategorized"
        net_cents_by_card_category[label] += amount_cents
      end

      income = consolidate(
        net_cents_by_label.merge(net_cents_by_card_category) { |_, a, b| a + b }
          .select { |_, cents| cents.positive? }
          .transform_keys { |label| INCOME_LABELS.fetch(label, label) },
        other_label: "Other income"
      )

      spending_by_group = Hash.new { |hash, group| hash[group] = {} }
      net_cents_by_label.each do |label, cents|
        next unless cents.negative?

        label = UNLINKED_SPENDING if label == UNLINKED
        group = EXPENSE_GROUPS.find { |_, labels| labels.include?(label) }&.first
        spending_by_group[group][label == "Other" ? "Other spending" : label] = cents.abs
      end
      net_cents_by_card_category.each do |label, cents|
        spending_by_group[CARD_GROUP][label] = cents.abs if cents.negative?
      end

      expenses = expense_tree(spending_by_group)

      totals = gross_totals

      return { nodes: [], links: [], **totals } if income.empty? && expenses.empty?

      difference = income.values.sum - expenses.sum { |_, cents, _| cents }
      income[BALANCE] = -difference if difference.negative?
      expenses << [BALANCE, difference, {}] if difference.positive?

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

    def non_card_totals
      items({ linked_object_type: { "$ne": "CardCharge" } })
        .group(Arel.sql(flow_type_sql))
        .sum(:amount_cents)
    end

    def flow_type_sql
      <<~SQL.squish
        CASE
          WHEN ledger_items.linked_object_type IN ('AchTransfer', 'PaypalTransfer', 'IncreaseCheck') AND EXISTS (
            SELECT 1 FROM employee_payments
            WHERE employee_payments.payout_type = ledger_items.linked_object_type
              AND employee_payments.payout_id = ledger_items.linked_object_id
          ) THEN '#{CONTRACTOR_PAYMENT}'
          WHEN ledger_items.linked_object_type IS NULL AND EXISTS (
            SELECT 1 FROM canonical_transactions
            WHERE canonical_transactions.ledger_item_id = ledger_items.id
              AND canonical_transactions.transaction_source_type = 'RawColumnTransaction'
              AND canonical_transactions.memo ~* '^\\s*GUSTO(\\s|$)'
          ) THEN '#{GUSTO}'
          WHEN ledger_items.linked_object_type IS NULL THEN '#{UNLINKED}'
          ELSE ledger_items.linked_object_type
        END
      SQL
    end

    def gross_totals
      { money_in_cents: items.where("ledger_items.amount_cents > 0").sum(:amount_cents), money_out_cents: -items.where("ledger_items.amount_cents < 0").sum(:amount_cents) }
    end

    def card_totals
      items({ linked_object_type: "CardCharge" })
        .joins("INNER JOIN card_charges ON card_charges.id = ledger_items.linked_object_id")
        .group(Arel.sql("lower(trim(split_part(card_charges.merchant_category, '*', 1)))"))
        .sum("ledger_items.amount_cents")
    end

    def expense_tree(spending_by_group)
      entries = spending_by_group.flat_map do |group, cents_by_label|
        next cents_by_label.map { |label, cents| [label, cents, {}] } if group.nil?

        children = consolidate(cents_by_label, other_label: "Other #{group.downcase}")
        next children.map { |label, cents| [label, cents, {}] } if children.size == 1

        [[group, children.values.sum, children]]
      end

      entries.sort_by { |name, cents, _| [name == "Other spending" ? 1 : 0, -cents] }
    end

    def build_graph(income, expenses)
      nodes = []
      links = []
      add_node = lambda do |name, kind|
        nodes << { name:, kind:, breakdown: @breakdowns[name] }.compact
        nodes.size - 1
      end
      add_link = ->(source, target, cents) { links << { source:, target:, value: cents / 100.0 } }

      income_indexes = income.map { |name, cents| [add_node.call(name, name == BALANCE ? "balance" : "income"), cents] }
      hub = add_node.call(@event.name, "hub")
      income_indexes.each { |index, cents| add_link.call(index, hub, cents) }

      expenses.each do |name, cents, children|
        kind = if name == BALANCE
                 "balance"
               else
                 children.empty? ? "expense" : "group"
               end
        node = add_node.call(name, kind)
        add_link.call(hub, node, cents)
        children.each { |child, child_cents| add_link.call(node, add_node.call(child, "expense"), child_cents) }
      end

      { nodes:, links: }
    end

    def consolidate(cents_by_label, other_label:)
      total = cents_by_label.values.sum
      sorted = cents_by_label.sort_by { |label, cents| [label == "Other" ? 1 : 0, -cents] }

      kept, folded = sorted.partition.with_index do |(label, cents), i|
        label != "Other" && i < MAX_NODES - 1 && cents >= total * MIN_SHARE
      end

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
