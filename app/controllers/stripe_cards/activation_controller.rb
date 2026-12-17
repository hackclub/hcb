# frozen_string_literal: true

module StripeCards
  class ActivationController < ApplicationController
    # Form for activating a card
    def new
      @pattern = current_user.stripe_cardholder&.stripe_cards&.where(initially_activated: false)&.first&.id
      skip_verify_authorized!
    end

    # Submit a last4 for activation
    def create
      @card = current_user.stripe_cardholder&.stripe_cards&.find_by(last4: params[:last4])

      if @card.nil?
        flash[:error] = "Card not found"
        skip_verify_authorized!
        redirect_back fallback_location: new_stripe_cards_activation_path and return
      end

      if @card.canceled?
        flash[:error] = "This card has been canceled and can't be activated."
        skip_verify_authorized!
        redirect_back fallback_location: new_stripe_cards_activation_path and return
      end

      authorize! @card, to: :activate?

      if @card.initially_activated?
        # Handle cards issued before activation feature launch
        if @card.created_at < Date.new(2024, 2, 22)
          flash[:success] = "Card activated!"
        else
          flash[:error] = "Card already activated"
        end
        redirect_to @card and return
      end

      if @card.replacement_for
        # Does this card replace another card? If so, attempt to cancel the old card
        suppress(Stripe::InvalidRequestError) do
          @card.replacement_for.cancel!(canceled_by: current_user)
        end
      end

      @card.update(initially_activated: true)
      # Turning a card on for the first time isn't an unfreeze
      @card.defrost!(log_activity: false)

      flash[:success] = "Card activated!"
      redirect_to @card
    end

  end
end
