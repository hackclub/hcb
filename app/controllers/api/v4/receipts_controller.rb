# frozen_string_literal: true

module Api
  module V4
    class ReceiptsController < ApplicationController
      # What `receiptable_id` may name. Each class only answers to its own
      # public ID prefix (txn_, rme_, usr_).
      RECEIPTABLE_CLASSES = %w[HcbCode Reimbursement::Expense User].freeze

      def index
        receiptable_id = params[:receiptable_id] || params[:transaction_id]

        unless receiptable_id.present?
          # No receiptable specified: return the current user's receipt bin.
          skip_verify_authorized!
          return @receipts = Receipt.in_receipt_bin.with_attached_file.includes(user: { profile_picture_attachment: :blob }).where(user: current_user)
        end

        receiptable = RECEIPTABLE_CLASSES.lazy.filter_map { |klass| klass.constantize.find_by_public_id(receiptable_id) }.first
        raise ActiveRecord::RecordNotFound if receiptable.nil?

        @receipts = case receiptable
                    when HcbCode, ::Reimbursement::Expense
                      authorize! receiptable, to: :show?
                      receiptable.receipts.with_attached_file.includes(user: { profile_picture_attachment: :blob })
                    when User
                      raise Authz::Forbidden unless receiptable == current_user

                      skip_verify_authorized!
                      Receipt.in_receipt_bin.with_attached_file.includes(user: { profile_picture_attachment: :blob }).where(user: receiptable)
                    else
                      raise ActiveRecord::RecordNotFound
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

        in_bin = @receipt.receiptable.nil?
        @receipt.destroy!
        ReceiptService::MatchLog.record!(receipt: @receipt, kind: "receipt_deleted", user: current_user) if in_bin
        render json: { message: "Receipt successfully deleted" }, status: :ok
      end

      require_oauth2_scope "receipts:write", :destroy

    end
  end
end
