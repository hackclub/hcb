# frozen_string_literal: true

module RepaymentService
  # Redoes an internal transfer that repaid several expenses (or only partly
  # repaid expenses) as repayments ("Mark as a repayment" on the transfer).
  # A transfer linked in place repays one transaction for its full amount; when
  # multiple expenses are picked or less than the full transfer is allocated, a
  # transfer back undoes it, a repayment transfer for each expense sends its
  # share again (taking that expense's category with no fee), and any remaining
  # amount is sent again as a plain internal transfer (with no fee).
  #
  # Because the original transfer was already approved and together these move
  # no net money, they are auto-approved together without admin review (see
  # Repayment::Split).
  #
  # Only transfers can be undone like this. Other money in, like a check, can
  # still only be linked to one expense (see RepaymentService::Mark).
  class Split
    # Raised with a message meant for whoever is splitting the transfer.
    class UserError < ArgumentError; end

    # amounts_by_hashid: each expense's hashid => the amount it was repaid, as
    # typed in the picker ("12.50"). Together they must not exceed the transfer.
    def initialize(ledger_item:, amounts_by_hashid:, created_by:)
      @ledger_item = ledger_item
      @amounts_by_hashid = amounts_by_hashid.to_h.transform_keys(&:to_s)
      @created_by = created_by
    end

    def run
      raise UserError, "Only a transfer from another organization can be split into repayments." unless splittable?
      raise UserError, "Pick at least one expense to repay." if @amounts_by_hashid.empty?

      expenses = Repayment.unrepaid_ledger_items(event).where_hashid(@amounts_by_hashid.keys).order(:id).to_a
      raise UserError, "One or more of the picked expenses can no longer be repaid." if expenses.size != @amounts_by_hashid.size

      amounts = amount_cents_by_expense(expenses)
      remainder_cents = transfer.amount - amounts.values.sum

      ActiveRecord::Base.transaction do
        # Lock both events in id order so concurrent opposite-direction splits
        # don't deadlock when DisbursementService::Create locks source_event.
        Event.where(id: [transfer.source_event_id, transfer.event_id]).order(:id).lock.load
        # Splitting or marking the same transfer at once would both get past
        # the checks above without this. Marking locks the same rows, and both
        # lock in id order, so they wait on each other instead of deadlocking.
        Ledger::Item.where(id: [@ledger_item.id, *expenses.map(&:id)]).order(:id).lock.load
        raise UserError, "This transfer has already been marked as a repayment." if Repayment.where(repaying_ledger_item_id: @ledger_item.id).exists?
        raise UserError, "This transfer has already been split into repayments." if Repayment::Split.active.exists?(original_disbursement_id: transfer.id)

        split = Repayment::Split.create!(original_disbursement: transfer, requested_by: @created_by)
        create_transfer!(split, source: transfer.destination_event, destination: transfer.source_event, cents: transfer.amount,
                                name: "Reversing #{transfer.name}", transfer_type: "transfer", category_assignment_strategy: "automatic")
        expenses.each do |expense|
          create_transfer!(split, source: transfer.source_event, destination: transfer.destination_event, cents: amounts[expense.id],
                                  name: "Repaying #{expense.memo}", transfer_type: "repayment", repaid_ledger_item_id: expense.id)
        end
        if remainder_cents.positive?
          create_transfer!(split, source: transfer.source_event, destination: transfer.destination_event, cents: remainder_cents,
                                  name: transfer.name, transfer_type: "transfer", category_assignment_strategy: "automatic")
        end

        split.approve!(@created_by)
        split
      end
    rescue ActiveRecord::RecordNotUnique
      raise UserError, "This transfer has already been split into repayments."
    rescue ActiveRecord::RecordInvalid, DisbursementService::Create::UserError => e
      raise UserError, e.message
    end

    private

    def event
      @event ||= @ledger_item.primary_ledger&.event
    end

    def transfer
      @transfer ||= @ledger_item.linked_object.disbursement
    end

    # The same transfers "Mark as a repayment" offers, for the same people.
    def splittable?
      event.present? &&
        @ledger_item.linked_object_type == "Disbursement::Incoming" &&
        Repayment.unused_repaying_ledger_items(event, @created_by).exists?(@ledger_item.id)
    end

    def amount_cents_by_expense(expenses)
      unrepaid = Repayment.unrepaid_cents_by_item(expenses)
      amounts = expenses.to_h do |expense|
        cents = Monetize.parse(@amounts_by_hashid[expense.hashid].to_s)&.cents.to_i
        unless cents.between?(1, unrepaid[expense.id])
          raise UserError, "Repay between $0.01 and the #{Money.from_cents(unrepaid[expense.id]).format} left to repay on #{expense.memo}."
        end

        [expense.id, cents]
      end

      total = amounts.values.sum
      if total > transfer.amount
        raise UserError, "The amounts add up to #{Money.from_cents(total).format}, which is more than the transfer's #{Money.from_cents(transfer.amount).format}."
      end
      if amounts.one? && total == transfer.amount
        raise UserError, "Pick at least two expenses, or less than the full transfer, to split it."
      end

      amounts
    end

    # Fronted on both sides so each organization's balance nets out where it
    # was; skip_auto_approve lets all transfers be created first and then
    # approved together by split.approve!.
    def create_transfer!(split, source:, destination:, cents:, name:, transfer_type:, **options)
      DisbursementService::Create.new(
        source_event_id: source.id,
        destination_event_id: destination.id,
        name: name.truncate(60), # the name field's limit
        amount: format("%.2f", cents / 100.0),
        requested_by_id: @created_by.id,
        skip_auto_approve: true,
        fronted: true,
        transfer_type:,
        repayment_split: split,
        **options
      ).run
    end

  end
end
