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
          uploads = receipt_uploads

          # One transaction, so a rejected receipt doesn't leave the expense behind.
          ActiveRecord::Base.transaction do
            @expense.save!
            attach_receipts(uploads)
          end

          render :show, status: :created
        end

        require_oauth2_scope "reimbursements:write", :create

        def update
          authorize! @expense

          attrs = expense_attrs
          uploads = receipt_uploads
          # Work on an instance of the new type, so its amount is computed with
          # that type's rate (a mileage expense's value is miles).
          @expense = @expense.becomes!(attrs[:type].constantize) if attrs[:type] && attrs[:type] != @expense.type

          ActiveRecord::Base.transaction do
            @expense.update!(attrs)
            attach_receipts(uploads)
          end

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

        # The files sent as `receipt`, checked before anything is saved. Only
        # uploads: Active Storage would read a string as a signed blob ID.
        def receipt_uploads
          return [] if params[:receipt].blank?

          uploads = params[:receipt].is_a?(Array) ? params[:receipt] : [params[:receipt]]
          raise ArgumentError, "receipt must be a file upload" unless uploads.all? { |upload| upload.respond_to?(:tempfile) }

          # Uploading a receipt takes the same scope here as on POST /receipts.
          scopes = current_token.scopes
          raise Authz::Forbidden if scopes.include?("restricted") && !scopes.include?("receipts:write")

          uploads
        end

        def attach_receipts(uploads)
          return if uploads.empty?

          ::ReceiptService::Create.new(
            uploader: current_user,
            attachments: uploads,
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
            # Float() only validates; the decimal column gets the original digits.
            raise ArgumentError, "value must be a number" unless Float(permitted[:value].to_s, exception: false)&.finite?

            attrs[:value] = permitted[:value].to_s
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
