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

    ACTIVE_SPLIT_INDEX = "index_repayment_splits_on_original_disbursement_id_active"

    # Each expense adds a transfer, all created in one request.
    MAX_EXPENSES = 15

    # amounts_by_hashid: each expense's hashid => the amount it was repaid, as
    # typed in the picker ("12.50"). Together they must not exceed the transfer.
    def initialize(ledger_item:, amounts_by_hashid:, created_by:)
      @ledger_item = ledger_item
      @amounts_by_hashid = amounts_by_hashid.to_h.transform_keys(&:to_s)
      @created_by = created_by
    end

    def run
      unless splittable?
        # Most often this is a second attempt, e.g. from another tab.
        raise UserError, "This transfer has already been split into repayments." if transfer_already_split?

        raise UserError, "Only a transfer from another organization can be split into repayments."
      end
      raise UserError, "A payment, or a transfer a fee was charged on, can only be marked as repaying one expense for its full amount." unless Repayment.splittable_transfer?(@ledger_item)
      raise UserError, "Pick at least one expense to repay." if @amounts_by_hashid.empty?
      raise UserError, "You can repay up to #{MAX_EXPENSES} expenses at a time." if @amounts_by_hashid.size > MAX_EXPENSES

      expenses = Repayment.unrepaid_ledger_items(event).where_hashid(@amounts_by_hashid.keys).order(:id).to_a
      raise UserError, "One or more of the picked expenses can no longer be repaid." if expenses.size != @amounts_by_hashid.size

      amounts = amount_cents_by_expense(expenses)
      remainder_cents = transfer.amount - amounts.values.sum

      ActiveRecord::Base.transaction do
        # Lock both events in id order so concurrent opposite-direction splits
        # don't deadlock when DisbursementService::Create locks source_event.
        # FOR NO KEY UPDATE for the same reason as there: a plain FOR UPDATE
        # would also deadlock with a transfer being made between the two.
        Event.where(id: [transfer.source_event_id, transfer.event_id]).order(:id).lock("FOR NO KEY UPDATE").load
        # Splitting or marking the same transfer at once would both get past
        # the checks above without this. Marking locks the same rows, and both
        # lock in id order, so they wait on each other instead of deadlocking.
        Ledger::Item.where(id: [@ledger_item.id, *expenses.map(&:id)]).order(:id).lock.load
        raise UserError, "This transfer has already been marked as a repayment." if Repayment.where(repaying_ledger_item_id: @ledger_item.id).exists?
        raise UserError, "This transfer has already been split into repayments." if Repayment::Split.active.exists?(original_disbursement_id: transfer.id)

        split = Repayment::Split.create!(original_disbursement: transfer, requested_by: @created_by)
        pending_transactions = []
        pending_transactions.concat create_transfer!(split, source: transfer.destination_event, destination: transfer.source_event, cents: transfer.amount,
                                                            name: "Reversing #{transfer.name}", transfer_type: "transfer", category_assignment_strategy: "automatic")
        expenses.each do |expense|
          pending_transactions.concat create_transfer!(split, source: transfer.source_event, destination: transfer.destination_event, cents: amounts[expense.id],
                                                              name: "Repaying #{expense.memo}", transfer_type: "repayment", repaid_ledger_item_id: expense.id)
        end
        if remainder_cents.positive?
          pending_transactions.concat create_transfer!(split, source: transfer.source_event, destination: transfer.destination_event, cents: remainder_cents,
                                                              name: transfer.name, transfer_type: "transfer", category_assignment_strategy: "automatic")
        end

        split.approve!(@created_by)
        assign_ledger_items!(pending_transactions)
        split
      end
    rescue ActiveRecord::RecordNotUnique => e
      # Only the one-active-split-per-transfer index means it was split;
      # anything else is some other request getting there first.
      raise UserError, "This transfer has already been split into repayments." if e.message.include?(ACTIVE_SPLIT_INDEX)

      raise UserError, "Something changed while marking this as a repayment. Please try again."
    rescue ActiveRecord::Deadlocked
      # Another transfer between the same organizations was being made at the
      # same moment. Nothing was saved.
      raise UserError, "Something changed while marking this as a repayment. Please try again."
    rescue ActiveRecord::RecordInvalid => e
      raise UserError, e.record&.errors&.full_messages&.to_sentence.presence || e.message
    rescue DisbursementService::Create::UserError => e
      raise UserError, e.message
    end

    private

    def event
      @event ||= @ledger_item.primary_ledger&.event
    end

    def transfer
      @transfer ||= @ledger_item.linked_object.disbursement
    end

    def transfer_already_split?
      @ledger_item.linked_object_type == "Disbursement::Incoming" &&
        Repayment::Split.active.exists?(original_disbursement_id: @ledger_item.linked_object_id)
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
    # approved together by split.approve!. Returns the transfer's pending
    # transactions (see assign_ledger_items!).
    def create_transfer!(split, source:, destination:, cents:, name:, transfer_type:, **options)
      service = DisbursementService::Create.new(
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
      )
      service.run
      service.canonical_pending_transactions
    end

    # A pending transaction counts toward a balance once it has a ledger item,
    # which it would otherwise only get after this transaction commits, one
    # pending transaction at a time. Partway through, an organization's balance
    # would include the money coming back to it without the money going out
    # again. Assigning the items here commits them all together. Money out goes
    # first so that no step along the way puts a balance above where it started.
    #
    # Each item is also linked to its transfer and mapped onto its ledger here,
    # rather than by the hooks that follow a commit, so it's committed complete.
    # Otherwise each item would be mapped three times: when created (still
    # empty), here, and again just before the commit because assigning it
    # touches it.
    def assign_ledger_items!(pending_transactions)
      outgoing, incoming = pending_transactions.partition { |cpt| cpt.amount_cents.negative? }
      (outgoing + incoming).each do |pending_transaction|
        Ledger::Item.no_touching { pending_transaction.assign_ledger_item!(map_on_create: false) }
        pending_transaction.ledger_item.assign_linked_object!
        pending_transaction.ledger_item.map!
      end
    end

  end
end
