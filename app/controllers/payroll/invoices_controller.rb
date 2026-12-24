# frozen_string_literal: true

module Payroll
  class InvoicesController < ApplicationController
    before_action :set_position, only: [:new, :create]
    before_action :set_invoice, only: [:show, :approve, :reject, :cancel]

    def new
      @invoice = @position.invoices.build
      authorize! @invoice
      @on_behalf = allowed_to?(:on_behalf?, @invoice)
      render layout: false
    end

    def create
      @invoice = @position.invoices.build(
        name: invoice_params[:name],
        description: invoice_params[:description],
        start_date: invoice_params[:start_date],
        end_date: invoice_params[:end_date],
        currency: @position.currency,
        amount_cents: Monetize.parse(invoice_params[:amount], @position.currency).cents
      )
      authorize! @invoice
      @on_behalf = allowed_to?(:on_behalf?, @invoice)

      attachments = Array(invoice_params[:file]).compact_blank
      if attachments.empty?
        flash.now[:error] = "Please attach an invoice or supporting document."
        return render_form_error
      end

      if @on_behalf && transaction_category_slug.nil?
        flash.now[:error] = "Choose a category for this payment."
        return render_form_error
      end

      ActiveRecord::Base.transaction do
        # Serializes submissions so an expired position's single final invoice
        # can't be exceeded by concurrent requests.
        @position.lock!
        @invoice.save!
        ::ReceiptService::Create.new(
          uploader: current_user,
          attachments:,
          upload_method: :contractor_invoice,
          receiptable: @invoice
        ).run!

        if @on_behalf && !@invoice.approve(reviewed_by: current_user, transaction_category_slug:)
          @invoice.errors.add(:base, insufficient_balance_message(@position.event))
          raise ActiveRecord::RecordInvalid.new(@invoice)
        end
      end

      if @on_behalf
        flash[:success] = "Invoice approved for #{@position.payee.display_name}! Payment will be sent after HCB review."
        redirect_to contractor_page
      else
        flash[:success] = "Invoice submitted for review."
        respond_to do |format|
          format.turbo_stream { render turbo_stream: turbo_stream.refresh(request_id: nil) }
          format.html { redirect_to my_pay_path }
        end
      end
    rescue ActiveRecord::RecordInvalid => e
      flash.now[:error] = e.record.errors.full_messages.to_sentence
      render_form_error
    end

    # The invoice's own page, where reviewers check the uploaded files against
    # the amount that will actually be paid, and approve or reject it.
    def show
      authorize! @invoice
      @position = @invoice.payroll_position
      # Oldest first, so the original invoice comes before any later additions
      @receipts = @invoice.receipts.with_attached_file.includes(:user).order(created_at: :asc)
    end

    def approve
      authorize! @invoice

      if transaction_category_slug.nil?
        flash[:error] = "Choose a category for this payment."
        return redirect_to payroll_invoice_path(@invoice)
      end

      if @invoice.approve(reviewed_by: current_user, transaction_category_slug:)
        flash[:success] = "Invoice approved! #{helpers.possessive(@invoice.payroll_position.payee.display_name)} payment will be sent after HCB review."
      elsif !@invoice.submitted?
        flash[:error] = already_reviewed_message
      else
        flash[:error] = insufficient_balance_message(@event)
      end

      redirect_to payroll_invoice_path(@invoice)
    end

    def reject
      authorize! @invoice

      if @invoice.reject(reviewed_by: current_user)
        flash[:success] = "Invoice rejected."
      else
        flash[:error] = already_reviewed_message
      end

      redirect_to payroll_invoice_path(@invoice)
    end

    def cancel
      authorize! @invoice

      if @invoice.cancel
        flash[:success] = "Invoice canceled."
      elsif @invoice.canceled?
        flash[:error] = "This invoice has already been canceled."
      else
        flash[:error] = "This invoice has already been #{@invoice.aasm_state} by #{@event.name} and can no longer be canceled."
      end

      redirect_to my_pay_path
    end

    private

    # The position an invoice is being submitted against. Access (i.e. that the
    # signed-in user belongs to the position's legal entity) is enforced by
    # Payroll::InvoicePolicy when we authorize the built invoice.
    def set_position
      @position = Payroll::Position.find_by_hashid!(params[:payroll_position_id])
    end

    def set_invoice
      @invoice = Payroll::Invoice.find_by_hashid!(params[:id])
      @event = @invoice.event
    end

    # The form targets _top so success can redirect; errors re-render only the form, inside its modal.
    def render_form_error
      render turbo_stream: turbo_stream.replace([@position, :invoice_form], template: "payroll/invoices/new"), status: :unprocessable_content
    end

    def already_reviewed_message
      return "This invoice was canceled by the contractor." if @invoice.canceled?

      "This invoice has already been reviewed."
    end

    def insufficient_balance_message(event)
      "Your organization doesn't have enough money to pay this invoice. Your balance is #{helpers.render_money(event.balance_available_v2_cents)}."
    end

    def contractor_page
      payroll_position_path(@invoice.payroll_position)
    end

    def invoice_params
      params.require(:payroll_invoice).permit(:name, :amount, :description, :start_date, :end_date, :transaction_category_slug, file: [])
    end

    # The category the approver picked for the payment, or nil if they didn't
    # pick one an organizer can choose.
    def transaction_category_slug
      slug = params.dig(:payroll_invoice, :transaction_category_slug)
      slug if TransactionCategory::Definition.payment_selectable.key?(slug)
    end

  end
end
