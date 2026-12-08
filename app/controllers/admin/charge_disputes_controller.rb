# frozen_string_literal: true

module Admin
  class ChargeDisputesController < BaseController
    before_action :set_charge_dispute, only: [:show, :accept]

    def index
      @status = params[:status].presence_in(ChargeDispute.statuses.keys + ["open"])
      @page = params[:page] || 1
      @per = safe_per(20)

      charge_disputes = ChargeDispute.includes(:disputable)
      charge_disputes = @status == "open" ? charge_disputes.open : charge_disputes.where(status: @status) if @status

      # Disputes waiting on a response first, soonest deadline first
      @charge_disputes = charge_disputes
                         .order(Arel.sql("status = 'needs_response' DESC, CASE WHEN status = 'needs_response' THEN evidence_due_by END ASC, created_at DESC"))
                         .page(@page).per(@per)
    end

    def show
    end

    def accept
      unless @charge_dispute.needs_response?
        return redirect_to admin_charge_dispute_path(@charge_dispute), flash: { error: "Only a dispute that needs a response can be accepted." }
      end

      StripeService::Dispute.close(@charge_dispute.stripe_dispute_id)
      ChargeDispute.sync!(@charge_dispute.stripe_dispute_id)

      redirect_to admin_charge_dispute_path(@charge_dispute), flash: { success: "Dispute accepted. The organization's managers have been emailed." }
    rescue Stripe::StripeError => e
      Rails.error.report(e)
      redirect_to admin_charge_dispute_path(@charge_dispute), flash: { error: "Stripe couldn't accept this dispute: #{e.message}" }
    end

    private

    def set_charge_dispute
      @charge_dispute = ChargeDispute.find(params[:id])
    end

  end
end
