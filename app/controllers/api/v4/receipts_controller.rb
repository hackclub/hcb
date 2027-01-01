# frozen_string_literal: true

module Api
  module V4
    class ReceiptsController < ApplicationController
      before_action :require_ledger_scope_to_expand_suggestions

      def index
        if params[:transaction_id].present?
          @hcb_code = HcbCode.find_by_public_id!(params[:transaction_id])
          authorize! @hcb_code, to: :show?
          @receipts = @hcb_code.receipts.with_attached_file.includes(user: { profile_picture_attachment: :blob })
        else
          skip_verify_authorized!
          @receipts = Receipt.in_receipt_bin.with_attached_file.includes(user: { profile_picture_attachment: :blob }).where(user: current_user)
          @suggested_pairings = current_user.receipt_bin.suggested_receipt_pairings.index_by(&:receipt_id)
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

      # Moves a receipt from the user's receipt bin onto a transaction.
      def update
        @receipt = authorize! Receipt.find_by_public_id!(params[:id]), to: :link?
        hcb_code = HcbCode.find_by_public_id!(params[:transaction_id])
        authorize! hcb_code, to: :link?, with: ReceiptablePolicy

        ledger_item = hcb_code.ledger_item
        raise ArgumentError, "This transaction doesn't accept receipts" unless ledger_item&.accepts_receipts?

        # Lock the receipt so two requests can't attach it to different transactions
        kind = Receipt.transaction do
          @receipt = Receipt.in_receipt_bin.lock.find(@receipt.id)
          pairing = @receipt.suggested_pairings.unreviewed.find_by(ledger_item:)

          if pairing
            pairing.receipt = @receipt
            pairing.ledger_item = ledger_item
            pairing.mark_accepted!
            "suggestion_accepted"
          else
            @receipt.update!(receiptable: ledger_item)
            "manually_linked"
          end
        end
        ReceiptService::MatchLog.record!(receipt: @receipt, kind:, ledger_item:, user: current_user)

        render "show"
      end

      require_oauth2_scope "receipts:write", :update

      # Dismisses one suggested transaction. The response has the next suggestion, if there is one.
      def ignore_suggestion
        @receipt = Receipt.find_by_public_id!(params[:id])
        authorize! @receipt, to: :link?
        ledger_item = HcbCode.find_by_public_id!(params[:transaction_id]).ledger_item
        pairing = @receipt.suggested_pairings.unreviewed.find_by!(ledger_item:)
        authorize! pairing, to: :ignore?

        pairing.mark_ignored!
        ReceiptService::MatchLog.record!(receipt: @receipt, kind: "suggestion_ignored", ledger_item:, user: current_user)

        @suggested_pairings = current_user.receipt_bin.suggested_receipt_pairings(receipt: @receipt).index_by(&:receipt_id)
        render "show"
      end

      require_oauth2_scope "receipts:write", :ignore_suggestion

      def destroy
        @receipt = Receipt.find_by_public_id(params[:id]) || Receipt.find_by_hashid!(params[:id]) # TODO: remove hash ID after mobile app update
        authorize! @receipt

        in_bin = @receipt.receiptable.nil?
        @receipt.destroy!
        ReceiptService::MatchLog.record!(receipt: @receipt, kind: "receipt_deleted", user: current_user) if in_bin
        render json: { message: "Receipt successfully deleted" }, status: :ok
      end

      require_oauth2_scope "receipts:write", :destroy

      private

      # Expanding a suggestion returns a whole transaction, so a restricted token needs the scope for reading those.
      def require_ledger_scope_to_expand_suggestions
        return unless @expand.include?(:suggested_transaction) && current_token.scopes.include?("restricted")

        raise Authz::Forbidden unless current_token.scopes.include?("ledgers:read")
      end

    end
  end
end
