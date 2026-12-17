# frozen_string_literal: true

class Ledger
  # Marks a transaction as a repayment of another on the same ledger. Repayment transfers between organizations live in
  # DisbursementsController.
  class RepaymentsController < ApplicationController
    before_action :set_item

    CANDIDATES_PER_PAGE = 25

    # Rows for the picker: the transactions this one could be matched with.
    def candidates
      authorize! @item, to: :mark_repayment?

      # The rows are ledger/_item, which reads these per item (see Ledger::Query#execute);
      # the author column is off, so the author isn't needed.
      @candidates = Repayment.picker_candidates(@item, current_user)
                             .order(datetime: :desc)
                             .preload(:linked_object, :tags, :hcb_code, primary_ledger: [:event, { card_grant: :event }])
                             .page(params[:page]).per(CANDIDATES_PER_PAGE)
      # A transfer can repay several expenses (see RepaymentService::Split), so its rows are ticked rather than chosen.
      @splittable = Repayment.splittable?(@item, current_user)
      @unrepaid_cents = Repayment.unrepaid_cents_by_item(@candidates.to_a)

      render layout: false
    end

    def create
      authorize! @item, to: :mark_repayment?

      hashids = Array(params[:other_ledger_item_ids]).compact_blank.uniq.presence || [params[:other_ledger_item_id]]

      begin
        if split?(hashids)
          transfers = RepaymentService::Split.new(ledger_item: @item, repaid_ledger_item_hashids: hashids, created_by: current_user).run
          repayments = transfers.count(&:transfer_type_repayment?)
          requested = "#{repayments} repayment #{"transfer".pluralize(repayments)}"
          flash[:success] = if transfers.any? { |transfer| transfer.repayment_split_role == :remainder }
                              "Requested a reversing transfer, #{requested}, and an internal transfer for the remainder. HCB staff will review them together."
                            else
                              "Requested a reversing transfer and #{requested}. HCB staff will review them together."
                            end
        else
          RepaymentService::Mark.new(ledger_item: @item, other_ledger_item_hashid: hashids.first, created_by: current_user).run
          flash[:success] = @item.amount_cents.negative? ? "Marked as repaid." : "Marked as a repayment."
        end
      rescue RepaymentService::Mark::UserError => e
        flash[:error] = e.message
      end

      redirect_back fallback_location: @item.hcb_code || @item.primary_ledger&.event
    end

    private

    # Several expenses, or one with less left to repay than the transfer, take
    # new transfers (see RepaymentService::Split). One that the transfer fits in is linked.
    def split?(hashids)
      return true if hashids.many?

      hashids.first.present? && Repayment.splittable?(@item, current_user) && !Repayment.match_candidates(@item, current_user).where_hashid(hashids).exists?
    end

    def set_item
      @item = Ledger::Item.find_by_hashid!(params[:item_id])
    end

  end

end
