# frozen_string_literal: true

class PaymentsController < ApplicationController
  include SetEvent

  before_action :set_event, only: [:new, :create]
  before_action :set_payment, only: [:show, :cancel, :retry]

  def show
    authorize! @payment
    @event = @payment.event
    @payout_method = @payment.payout_method
  end

  def new
    authorize! @event, with: PaymentPolicy
    @payment = Payment.new(purpose: params[:purpose])
    @payment.amount_cents = params[:amount_cents] if params[:amount_cents]
    @payee = @event.payees.not_archived.find_by_hashid(params[:payee_id]) if params[:payee_id].present?
    @recent_payments = @payee.payments.order(created_at: :desc).limit(5) if @payee
    render layout: "transfer"
  end

  def create
    authorize! @event, with: PaymentPolicy

    @payee = @event.payees.not_archived.find_by_hashid(payment_params[:payee_id])
    @legal_entity = @payee&.legal_entity
    @payment = Payment.new(payment_params.except(:payee_id, :file).merge(creator: current_user, payee: @payee, currency: "USD"))

    payout_method_type = params.dig(:user, :payout_method_type).presence

    PaymentService::Create.new(
      payment: @payment,
      files: payment_params[:file],
      upload_method: :transfer_create_page,
      payout_method_type:,
      payout_method_attrs: LegalEntity::PayoutMethod.details_params_from(params, payout_method_type)
    ).run!

    flash[:success] = "Payment submitted for review"
    redirect_to payment_path(@payment)
  rescue ActiveRecord::RecordInvalid, PaymentService::Create::Error => e
    flash.now[:error] = e.message
    render :new, layout: "transfer", status: :unprocessable_content
  end

  def cancel
    authorize! @payment

    @payment.mark_canceled!(current_user)

    flash[:success] = "Payment canceled"
    redirect_back_or_to payment_path(@payment)
  end

  def retry
    authorize! @payment

    begin
      @payment.retry!
    rescue ArgumentError => e
      flash[:error] = e.message
    end

    redirect_to @payment
  end

  private

  def payment_params
    params.require(:payment).permit(:amount, :purpose, :payee_id, :classification, file: [])
  end

  def set_payment
    @payment = Payment.find(params[:id])
  end

end
