# frozen_string_literal: true

module Api
  module V4
    module Reimbursement
      class ExpensesController < ApplicationController
        # The types a client may pick. Fees are left out on purpose: HCB adds
        # them, and they're paid out without counting toward the report's total.
        EXPENSE_TYPES = {
          "standard" => ::Reimbursement::Expense,
          "mileage"  => ::Reimbursement::Expense::Mileage
        }.freeze

        before_action :set_expense, only: [:show, :update, :destroy]

        def index
          @report = ::Reimbursement::Report.find_by_public_id!(params[:report_id])
          authorize! @report, to: :show?
          expenses = @report.expenses.includes(:report).order(:expense_number)
          @expenses = paginate_cursor(expenses.to_a, &:public_id)
        end

        require_oauth2_scope "reimbursements:read", :index

        def show
          authorize! @expense
        end

        require_oauth2_scope "reimbursements:read", :show

        def create
          @report = ::Reimbursement::Report.find_by_public_id!(params[:report_id])

          attrs = expense_attrs
          # Mileage is travel unless the client says otherwise, as on the web.
          attrs[:transaction_category_slug] ||= "travel" if attrs[:type] == ::Reimbursement::Expense::Mileage.name

          @expense = @report.expenses.build(attrs)

          authorize! @expense

          @expense.save!

          attach_receipt

          render :show, status: :created
        end

        require_oauth2_scope "reimbursements:write", :create

        def update
          authorize! @expense

          attrs = expense_attrs
          # Work on an instance of the new type, so its amount is computed with
          # that type's rate (a mileage expense's value is miles).
          @expense = @expense.becomes!(attrs[:type].constantize) if attrs[:type] && attrs[:type] != @expense.type

          @expense.update!(attrs)

          attach_receipt

          render :show, status: :ok
        end

        require_oauth2_scope "reimbursements:write", :update

        def destroy
          authorize! @expense
          @expense.destroy!
          render json: { message: "Expense successfully deleted" }, status: :ok
        end

        require_oauth2_scope "reimbursements:write", :destroy

        private

        def set_expense
          @expense = ::Reimbursement::Expense.find_by_public_id!(params[:id])
        end

        def attach_receipt
          return if params[:receipt].blank?

          ::ReceiptService::Create.new(
            uploader: current_user,
            attachments: Array(params[:receipt]),
            upload_method: :api,
            receiptable: @expense
          ).run!
        end

        # `category` is the expense's transaction category slug, and
        # `expense_type` one of EXPENSE_TYPES. The STI `type` column is never
        # taken from the request.
        def expense_attrs
          permitted = params.fetch(:reimbursement_expense, {}).permit(:memo, :description, :category, :expense_type, :value)
          attrs = permitted.slice(:memo, :description).to_h.symbolize_keys

          attrs[:transaction_category_slug] = permitted[:category].presence if permitted.key?(:category)

          if permitted.key?(:value)
            raise ArgumentError, "value must be a number" if permitted[:value].blank?

            attrs[:value] = permitted[:value]
          end

          if permitted.key?(:expense_type)
            klass = EXPENSE_TYPES[permitted[:expense_type]]
            raise ArgumentError, "expense_type must be one of: #{EXPENSE_TYPES.keys.join(", ")}" if klass.nil?

            attrs[:type] = klass.name
          end

          attrs
        end

      end
    end
  end
end
