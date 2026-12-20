# frozen_string_literal: true

class Ledger
  # Marks a transaction as a repayment of another on the same ledger, or splits
  # a transfer from another organization into repayments of several expenses.
  # Repayment transfers sent from the transfer form live in
  # DisbursementsController.
  class RepaymentsController < ApplicationController
    before_action :set_item

    CANDIDATES_PER_PAGE = 25

    # Rows for the picker: the transactions this one could be matched with.
    def candidates
      authorize! @item, to: :mark_repayment?

      # The rows are ledger/_item, which reads these per item (see Ledger::Query#execute);
      # the author column is off, so the author isn't needed.
      @candidates = Repayment.match_candidates(@item, current_user)
                             .order(datetime: :desc)
                             .preload(:linked_object, :tags, :hcb_code, primary_ledger: [:event, { card_grant: :event }])
                             .page(params[:page]).per(CANDIDATES_PER_PAGE)
      @unrepaid_cents = @item.amount_cents.negative? ? {} : Repayment.unrepaid_cents_by_item(@candidates.to_a)

      render layout: false
    end

    def create
      authorize! @item, to: :mark_repayment?

      begin
        if split_request?
          split = RepaymentService::Split.new(ledger_item: @item, amounts_by_hashid: amounts, created_by: current_user).run
          flash[:success] = split_success_message(split)
        else
          mark
          flash[:success] = @item.amount_cents.negative? ? "Marked as repaid." : "Marked as a repayment."
        end
      rescue RepaymentService::Mark::UserError, RepaymentService::Split::UserError => e
        flash[:error] = e.message
      end

      redirect_back fallback_location: @item.hcb_code || @item.primary_ledger&.event
    end

    private

    # A transfer's picker sends each picked expense's hashid => amount, so
    # several can share it (or part of the transfer can remain an internal
    # transfer); other pickers send the one transaction picked.
    def amounts
      @amounts ||= params.slice(:repaid_amounts).permit(repaid_amounts: {})[:repaid_amounts].to_h
    end

    def split_request?
      return true if amounts.size > 1
      return false unless amounts.one? && Repayment.splittable_transfer?(@item)

      Monetize.parse(amounts.values.first.to_s)&.cents.to_i != @item.amount_cents
    end

    def split_success_message(split)
      sender = split.original_disbursement.source_event.name
      count = split.repayments.size
      repayments = "#{count} #{"repayment".pluralize(count)}"
      if (remainder = split.remainder)
        "Undid this transfer back to #{sender} and sent #{repayments} plus a #{Money.from_cents(remainder.amount).format} internal transfer in its place."
      else
        "Undid this transfer back to #{sender} and sent #{repayments} in its place."
      end
    end

    def mark
      hashid = params[:other_ledger_item_id]
      if amounts.one?
        hashid, amount = amounts.first
        # A transaction is linked for the whole amount of the money in.
        if Monetize.parse(amount.to_s)&.cents.to_i != @item.amount_cents
          raise RepaymentService::Mark::UserError, "The amount needs to match the transfer's #{@item.amount.format}."
        end
      end

      RepaymentService::Mark.new(ledger_item: @item, other_ledger_item_hashid: hashid, created_by: current_user).run
    end

    def set_item
      @item = Ledger::Item.find_by_hashid!(params[:item_id])
    end

  end

end
