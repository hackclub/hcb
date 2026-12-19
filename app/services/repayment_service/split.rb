# frozen_string_literal: true

module RepaymentService
  # Redoes an internal transfer that repaid several expenses as repayments
  # ("This was a repayment" on the transfer, with more than one expense
  # picked). A transfer repays one transaction, so this one can't just be
  # linked: a transfer back undoes it, then a repayment transfer for each
  # expense sends its share again, taking that expense's category with no fee.
  # They're reviewed together (see Repayment::Split).
  #
  # Only transfers can be undone like this. Other money in, like a check, can
  # still only be linked to one expense (see RepaymentService::Mark).
  class Split
    # Raised with a message meant for whoever is splitting the transfer.
    class UserError < ArgumentError; end

    # amounts_by_hashid: each expense's hashid => the amount it was repaid, as
    # typed in the picker ("12.50"). Together they must add up to the transfer.
    def initialize(ledger_item:, amounts_by_hashid:, created_by:)
      @ledger_item = ledger_item
      @amounts_by_hashid = amounts_by_hashid.to_h.transform_keys(&:to_s)
      @created_by = created_by
    end

    def run
      raise UserError, "Only a transfer from another organization can be split across several expenses." unless splittable?
      raise UserError, "Pick at least two expenses to split the transfer across." if @amounts_by_hashid.size < 2

      expenses = Repayment.unrepaid_ledger_items(event).where_hashid(@amounts_by_hashid.keys).order(:id).to_a
      raise UserError, "One or more of the picked expenses can no longer be repaid." if expenses.size != @amounts_by_hashid.size

      amounts = amount_cents_by_expense(expenses)

      ActiveRecord::Base.transaction do
        # Splitting or marking the same transfer at once would both get past
        # the checks above without this. Marking locks the same rows, and both
        # lock in id order, so they wait on each other instead of deadlocking.
        Ledger::Item.where(id: [@ledger_item.id, *expenses.map(&:id)]).order(:id).lock.load
        raise UserError, "This transfer has already been marked as a repayment." if Repayment.where(repaying_ledger_item_id: @ledger_item.id).exists?
        raise UserError, "This transfer is already being split into repayments." if Repayment::Split.active.exists?(original_disbursement_id: transfer.id)

        split = Repayment::Split.create!(original_disbursement: transfer, requested_by: @created_by)
        create_transfer!(split, source: transfer.destination_event, destination: transfer.source_event, cents: transfer.amount,
                                name: "Reversing #{transfer.name}", transfer_type: "transfer", category_assignment_strategy: "automatic")
        expenses.each do |expense|
          create_transfer!(split, source: transfer.source_event, destination: transfer.destination_event, cents: amounts[expense.id],
                                  name: "Repaying #{expense.memo}", transfer_type: "repayment", repaid_ledger_item_id: expense.id)
        end
        split
      end
    rescue ActiveRecord::RecordNotUnique
      raise UserError, "This transfer is already being split into repayments."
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

    # The same transfers "This was a repayment" offers, for the same people.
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
      if total != transfer.amount
        raise UserError, "The amounts add up to #{Money.from_cents(total).format}, but the transfer was #{Money.from_cents(transfer.amount).format}. They need to match."
      end

      amounts
    end

    # Fronted on both sides, so while they're reviewed, each organization's
    # balance nets out to where it was.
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
