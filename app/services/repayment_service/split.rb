# frozen_string_literal: true

module RepaymentService
  # Fixes a plain transfer that paid back several of the recipient's expenses.
  # A repayment repays one expense, so the transfer is undone and redone: one
  # transfer sends the money back, and a repayment transfer per expense sends
  # it again. They're real transfers that staff review as one set (see
  # Disbursement#review_group).
  class Split
    UserError = Mark::UserError

    NOT_SPLITTABLE = "This transaction can't be marked as a repayment."

    def initialize(ledger_item:, repaid_ledger_item_hashids:, created_by:)
      @ledger_item = ledger_item
      @hashids = repaid_ledger_item_hashids.uniq
      @created_by = created_by
    end

    def run
      raise UserError, NOT_SPLITTABLE unless @ledger_item.linked_object_type == "Disbursement::Incoming"

      transfer = @ledger_item.linked_object.disbursement

      ActiveRecord::Base.transaction do
        # Two people splitting the same transfer at once would both find it unsplit without this.
        transfer.lock!
        # The transfer's own item too, so it can't be linked to one expense
        # (see Mark) meanwhile. Sorted so overlapping splits lock in the same order.
        ids = Ledger::Item.where_hashid(@hashids).ids
        Ledger::Item.where(id: [@ledger_item.id, *ids]).order(:id).lock.load
        raise UserError, NOT_SPLITTABLE unless @hashids.many? && Repayment.splittable?(@ledger_item, @created_by)

        expenses = Repayment.picker_candidates(@ledger_item, @created_by).where(id: ids).order(:id).to_a
        unrepaid_cents = Repayment.unrepaid_cents_by_item(expenses)
        raise UserError, "One of the selected expenses changed or was repaid before you submitted. Refresh and try again." if expenses.size != @hashids.size || unrepaid_cents.value?(0)
        raise UserError, "Selected expenses must add up to the transfer amount. Review your selection and try again." if unrepaid_cents.values.sum != transfer.amount

        reversal = create_transfer(
          transfer,
          source_event_id: transfer.destination_event.id,
          destination_event_id: transfer.source_event.id,
          name: "Reversing: #{transfer.name}".truncate(60), # the name field's limit
          amount_cents: transfer.amount,
          transfer_type: "transfer",
          # Each side undoes the original's other side, whatever it has been recategorized as since.
          source_transaction_category_slug: transfer.destination_transaction_category&.slug,
          destination_transaction_category_slug: transfer.source_transaction_category&.slug,
          category_assignment_strategy: "automatic"
        )
        repayments = expenses.each_with_index.map do |expense, index|
          create_transfer(
            transfer,
            source_event_id: transfer.source_event.id,
            destination_event_id: transfer.destination_event.id,
            # Not the expense's memo: the sender's ledger may be read by people who can't read the recipient's.
            name: "Repayment #{index + 1} of #{expenses.size}: #{transfer.name}".truncate(60),
            amount_cents: unrepaid_cents[expense.id],
            transfer_type: "repayment",
            repaid_ledger_item_id: expense.id
          )
        end

        [reversal, *repayments]
      end
    rescue ActiveRecord::RecordInvalid, DisbursementService::Create::UserError
      raise UserError, "Couldn't create the repayment transfers. One of the organizations may be frozen. Try again, or contact HCB if this keeps happening."
    end

    private

    def create_transfer(original, amount_cents:, **attrs)
      DisbursementService::Create.new(
        **attrs,
        amount: format("%.2f", amount_cents / 100.0),
        requested_by_id: @created_by.id,
        repayment_split_of_id: original.id,
        # The set sends the same amount each way, so fronting every side keeps
        # both balances where they were while it's in review.
        fronted: true,
        # Reviewed as a set, even when an admin asks.
        skip_auto_approve: true
      ).run
    end

  end
end
