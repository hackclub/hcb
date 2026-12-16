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
      cards = StripeCard.where(stripe_cardholder: current_user.stripe_cardholder, last4: params[:last4])
      # replacement cards share the same last4 with the replaced card, this handles that
      @card = cards.where.not(stripe_status: "canceled").order(created_at: :desc).first || cards.first

      if @card.nil?
        flash[:error] = "Card not found"
        skip_verify_authorized!
        redirect_back fallback_location: new_stripe_cards_activation_path and return
      end

      if @card.canceled?
        flash[:error] = "Card has been canceled, it can't be activated."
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

      @card.activate!(activated_by: current_user)

      flash[:success] = @card.frozen? ? "Card activated! It's frozen, like the card it replaces." : "Card activated!"
      redirect_to @card
    end

  end
end
