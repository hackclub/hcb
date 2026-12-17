# frozen_string_literal: true

module StripeCards
  class ReplacementsController < ApplicationController
    class AlreadyReplacedError < StandardError; end

    before_action :set_stripe_card
    before_action :set_dispute
    before_action :set_flow, only: :new
    before_action :set_reason, only: :create

    def new
      authorize! @stripe_card, to: @flow.policy_query
      raise ActionController::BadRequest, "This card can't be replaced this way" unless @flow.available?

      @step = @flow.find_step(params[:step])

      render layout: false
    end

    def create
      policy_query = StripeCard::ReplacementFlow.policy_query_for(@reason)
      authorize! @stripe_card, to: policy_query

      was_canceled = @stripe_card.canceled?
      replacement_ids = @stripe_card.replacements.ids
      failure = nil

      replacement = @stripe_card.with_lock do
        raise AlreadyReplacedError unless allowed_to?(policy_query, @stripe_card)

        ::StripeCardService::Replace.new(
          stripe_card: @stripe_card,
          reason: @reason,
          ip_address: current_session.ip,
          shipping_address: params.fetch(:shipping_address, {}).permit(*StripeCard::ReplacementFlow::SHIPPING_ADDRESS_FIELDS).to_h
        ).run
      rescue AlreadyReplacedError
        raise
      rescue => e
        # Raised outside the lock, so what was already done on Stripe (like canceling the card) stays recorded here
        failure = e
        nil
      end
      raise failure if failure

      flash[:success] = success_message(replacement)
      # The dispute form is on another site, which would swallow this flash, so
      # the replacement's page links to it instead
      redirect_to stripe_card_path(replacement, dispute: @dispute&.hashid)
    rescue AlreadyReplacedError
      replacement = @stripe_card.replacement
      redirect_to replacement ? stripe_card_path(replacement, dispute: @dispute&.hashid) : @stripe_card, flash: { info: "This card has already been replaced." }
    rescue ::StripeCardService::Replace::InvalidShippingAddressError, ::StripeCardService::Replace::InvalidReplacementError => e
      redirect_to @stripe_card, flash: { error: e.message }
    rescue ::StripeCardService::Replace::OrderFailedError => e
      Rails.error.report(e)
      redirect_to @stripe_card, flash: { error: "Your card was canceled, but we couldn't order its replacement. Please contact hcb@hackclub.com and we'll sort it out." }
    rescue Authz::NotAuthorized
      raise
    rescue => e
      Rails.error.report(e)
      @stripe_card.reload
      if @stripe_card.canceled? != was_canceled || @stripe_card.replacements.ids != replacement_ids
        redirect_to @stripe_card, flash: { error: "Something went wrong partway through replacing your card. Please contact hcb@hackclub.com and we'll sort it out." }
      else
        redirect_to @stripe_card, flash: { error: "We couldn't replace your card. Your current card hasn't been changed." }
      end
    end

    private

    def success_message(replacement)
      if replacement.virtual? && replacement.frozen?
        "Your replacement card is ready, and frozen like the card it replaces."
      elsif ::StripeCardService::Replace::CANCEL_FIRST_REASONS.include?(@reason)
        if replacement.virtual?
          "Your card was canceled, and your replacement card with a new card number is ready to use."
        else
          "Your card was canceled, and your replacement card is on its way. Activate it once it arrives."
        end
      elsif replacement.virtual?
        "Your replacement card is ready to use, and your old card has been canceled."
      elsif @stripe_card.canceled?
        "Your replacement card is on its way. Activate it once it arrives."
      elsif @reason == "expired"
        "Your replacement card is on its way! Your current card will keep working until it expires or you activate the new one."
      else
        "Your replacement card is on its way! Your current card will keep working until you activate the new one."
      end
    end

    def set_stripe_card
      @stripe_card = StripeCard.find(params[:stripe_card_id])
    end

    def set_flow
      unless StripeCard::ReplacementFlow.supported?(params[:flow])
        skip_verify_authorized!
        raise ActionController::BadRequest, "Unsupported replacement flow"
      end

      @flow = StripeCard::ReplacementFlow.new(stripe_card: @stripe_card, flow: params[:flow], reason: params[:reason], dispute: @dispute,
                                              shipping_address: params.fetch(:shipping_address, {}).permit(*StripeCard::ReplacementFlow::SHIPPING_ADDRESS_FIELDS).to_h)
    end

    def set_dispute
      return if params[:dispute].blank?

      hcb_code = HcbCode.find_by_hashid(params[:dispute])
      @dispute = hcb_code if hcb_code&.stripe_card == @stripe_card
    end

    def set_reason
      unless ::StripeCardService::Replace::REASONS.include?(params[:reason])
        skip_verify_authorized!
        raise ActionController::BadRequest, "Unsupported replacement reason"
      end

      @reason = params[:reason]
    end

  end
end
