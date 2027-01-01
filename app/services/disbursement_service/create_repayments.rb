# frozen_string_literal: true

module DisbursementService
  # Repays some of the destination's transactions. Each repayment repays one
  # transaction, so each gets a transfer of its own, which takes that
  # transaction's category. `repaid_cents` (ledger item id => cents) says how
  # much to repay on each; without it, one transaction is repaid by `amount`,
  # so it can be repaid in part, and several are each repaid in full. Unless
  # it's one transaction without `repaid_cents`, `amount` must be the total.
  # All or nothing.
  class CreateRepayments
    # `repaid_ledger_items` must already be the destination's unrepaid
    # expenses, and `repaid_cents` must fit what's left on each: callers check
    # both so they can word their own errors. The rest is passed to each
    # `DisbursementService::Create`.
    def initialize(repaid_ledger_items:, repaid_cents: nil, skip_balance_check: false, **create_args)
      # Sorted so transfers repaying overlapping transactions lock them in the same order.
      @repaid_ledger_items = repaid_ledger_items.sort_by(&:id)
      @repaid_cents = repaid_cents
      @skip_balance_check = skip_balance_check
      @create_args = create_args
    end

    def run
      raise Create::UserError, "Choose the transaction you're repaying." if @repaid_ledger_items.empty?
      return [create(@repaid_ledger_items.sole, name: @create_args[:name], amount: @create_args[:amount])] if @repaid_ledger_items.one? && @repaid_cents.nil?

      repaid_cents = @repaid_cents || Repayment.unrepaid_cents_by_item(@repaid_ledger_items)
      total_cents = @repaid_ledger_items.sum { |item| repaid_cents.fetch(item.id) }
      if Monetize.parse(@create_args[:amount])&.cents != total_cents
        raise Create::UserError, "Amount must match the selected expense total. Review your selection and try again."
      end
      return [create(@repaid_ledger_items.sole, name: @create_args[:name], amount: Money.from_cents(total_cents))] if @repaid_ledger_items.one?

      # Each transfer checks the balance for itself, but the balance doesn't
      # go down until they're all committed, so the total is checked here.
      unless @skip_balance_check || Shared::AmpleBalance.ample_balance?(total_cents, Event.find(@create_args[:source_event_id]))
        raise Create::UserError, "You don't have enough money to send these transfers."
      end

      # One failing (e.g. not enough money) undoes the rest.
      ActiveRecord::Base.transaction do
        @repaid_ledger_items.map do |item|
          create(item, name: "Repaying #{item.memo}".truncate(60), # the name field's limit
                       amount: Money.from_cents(repaid_cents.fetch(item.id)))
        end
      end
    end

    private

    def create(item, name:, amount:)
      Create.new(**@create_args, name:, amount:, transfer_type: "repayment", repaid_ledger_item_id: item.id).run
    end

  end
end
