# frozen_string_literal: true

module Api
  module V4
    class ReceiptsController < ApplicationController
      def index
        if params[:transaction_id].present?
          @hcb_code = HcbCode.find_by_public_id!(params[:transaction_id])
          authorize! @hcb_code, to: :show?
          @receipts = @hcb_code.receipts.with_attached_file.includes(user: { profile_picture_attachment: :blob })
        else
          skip_verify_authorized!
          @receipts = Receipt.in_receipt_bin.with_attached_file.includes(user: { profile_picture_attachment: :blob }).where(user: current_user)
        end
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

        receiptable = @receipt.receiptable
        in_bin = receiptable.nil?
        @receipt.destroy!
        ReceiptService::MatchLog.record!(receipt: @receipt, kind: "receipt_deleted", user: current_user) if in_bin
        @receipt.record_ledger_activity(:destroy, owner: current_user, ledger_item: receiptable)
        render json: { message: "Receipt successfully deleted" }, status: :ok
      end

      require_oauth2_scope "receipts:write", :destroy

    end
  end
end
