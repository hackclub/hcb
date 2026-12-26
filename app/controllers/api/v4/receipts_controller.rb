# frozen_string_literal: true

module Api
  module V4
    class ReceiptsController < ApplicationController
      def index
        receiptable_id = params[:receiptable_id].presence || params[:transaction_id].presence

        # No receiptable, or the current user themselves: their receipt bin.
        if receiptable_id.nil? || receiptable_id == current_user.public_id
          skip_verify_authorized!
          return @receipts = Receipt.in_receipt_bin.with_attached_file.includes(user: { profile_picture_attachment: :blob }).where(user: current_user)
        end

        # A reimbursement expense (rme_) or, as before, a transaction (txn_).
        # Anything else, another user's ID included, is a 404.
        receiptable = if receiptable_id.to_s.start_with?("#{::Reimbursement::Expense.get_public_id_prefix}_")
                        ::Reimbursement::Expense.find_by_public_id!(receiptable_id)
                      else
                        HcbCode.find_by_public_id!(receiptable_id)
                      end

        authorize! receiptable, to: :show?
        @receipts = receiptable.receipts.with_attached_file.includes(user: { profile_picture_attachment: :blob })
      end

      require_oauth2_scope "receipts:read", :index

      def create
        if params[:transaction_id].present?
          @hcb_code = HcbCode.find_by_public_id!(params[:transaction_id])
          authorize! @hcb_code, to: :upload?, with: ReceiptablePolicy
        else
          skip_verify_authorized!
        end
        @receipt = Receipt.create!(file: params[:file], receiptable: @hcb_code&.ledger_item, user: current_user, upload_method: :api)

        render "show", status: :created
      end

      require_oauth2_scope "receipts:write", :create

      def destroy
        @receipt = Receipt.find_by_public_id(params[:id]) || Receipt.find_by_hashid!(params[:id]) # TODO: remove hash ID after mobile app update
        authorize! @receipt

        in_bin = @receipt.receiptable.nil?
        @receipt.destroy!
        ReceiptService::MatchLog.record!(receipt: @receipt, kind: "receipt_deleted", user: current_user) if in_bin
        render json: { message: "Receipt successfully deleted" }, status: :ok
      end

      require_oauth2_scope "receipts:write", :destroy

    end
  end
end
