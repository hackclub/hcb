# frozen_string_literal: true

module StripeCardService
  # https://docs.stripe.com/issuing/cards/replacements
  class Replace
    REASONS = %w[expired damaged lost stolen].freeze

    CANCEL_FIRST_REASONS = %w[lost stolen].freeze

    REQUIRED_SHIPPING_FIELDS = %i[name line1 city state postal_code].freeze

    class InvalidShippingAddressError < StandardError; end

    class OrderFailedError < StandardError; end

    class InvalidReplacementError < StandardError; end

    def initialize(stripe_card:, reason:, ip_address:, shipping_address: nil)
      @stripe_card = stripe_card
      @reason = reason.to_s
      @ip_address = ip_address
      @shipping_address = (shipping_address || {}).to_h.symbolize_keys.transform_values { |value| value.to_s.strip.presence }
    end

    def run
      raise ArgumentError, "#{@reason.inspect} is not a supported replacement reason" unless REASONS.include?(@reason)
      raise ArgumentError, "a canceled card can't be replaced" if @stripe_card.canceled? && @reason != "expired"
      raise ArgumentError, "only physical cards can be replaced as #{@reason}" if @stripe_card.virtual? && StripeCard::ReplacementFlow::PHYSICAL_ONLY_REASONS.include?(@reason)
      raise ArgumentError, "a lost or stolen card needs a new card number" if @reason == "expired" && canceled_as_lost_or_stolen?

      validate_shipping_address! if @stripe_card.physical?
      # Before anything is canceled, so a replacement that can't be ordered leaves the card as it was
      validate_replacement!

      # A freeze carries over to the replacement, and can't be read once the card
      # is canceled. This includes the freeze on the card an unactivated
      # replacement replaces, which is canceled below too.
      @frozen_by = @stripe_card.effective_frozen_by

      return order_replacement! unless CANCEL_FIRST_REASONS.include?(@reason)

      @stripe_card.replacement.cancel!(cancellation_reason: @reason) if @stripe_card.live_replacement?
      # A replacement for an expired or damaged card that hasn't been activated yet
      # shares its number with the card it replaces, which is still active
      predecessor = @stripe_card.replacement_for
      if predecessor && !predecessor.canceled? && (@stripe_card.replaced_for_expired? || @stripe_card.replaced_for_damaged?)
        predecessor.cancel!(cancellation_reason: @reason)
      end
      @stripe_card.cancel!(cancellation_reason: @reason)

      begin
        order_replacement!
      rescue => e
        raise OrderFailedError, "Card #{@stripe_card.id} was canceled as #{@reason}, but its replacement could not be ordered: #{e.message}"
      end
    end

    private

    def order_replacement!
      replacement = create_replacement!
      replacement.update(name: @stripe_card.name) if @stripe_card.name.present?
      if replacement.virtual?
        activate!(replacement)
      elsif @frozen_by
        # Recorded so activating it keeps the freeze, even once the card it
        # replaces is canceled (see StripeCard#effective_frozen_by)
        replacement.update!(last_frozen_by: @frozen_by)
      end

      replacement
    end

    def create_replacement!
      create_service.run
    end

    def create_service
      @create_service ||= StripeCardService::Create.new(
        current_user: @stripe_card.user,
        ip_address: @ip_address,
        event_id: @stripe_card.event_id,
        card_type: @stripe_card.card_type,
        replacement_for: @stripe_card,
        replacement_reason: @reason,
        cash_withdrawal_enabled: @stripe_card.cash_withdrawal_enabled,
        spending_controls:,
        **shipping_attrs
      )
    end

    SPENDING_CONTROL_KEYS = %i[allowed_categories blocked_categories allowed_merchant_countries blocked_merchant_countries spending_limits].freeze

    # Carries over limits an admin set on the card being replaced
    def spending_controls
      # Not the card's memoized stripe_obj, which canceling it would then sync from
      controls = ::Stripe::Issuing::Card.retrieve(id: @stripe_card.stripe_id)[:spending_controls]
      return if controls.blank?

      controls = controls.to_hash.symbolize_keys.slice(*SPENDING_CONTROL_KEYS).compact
      controls[:spending_limits] = controls[:spending_limits]&.map { |limit| limit.to_hash.symbolize_keys.compact }
      controls.compact.presence
    end

    def validate_replacement!
      create_service.validate!
    rescue ActiveRecord::RecordInvalid => e
      raise InvalidReplacementError, e.record.errors.full_messages.to_sentence
    rescue ArgumentError
      raise InvalidReplacementError, "#{@stripe_card.event.name} can't issue new cards right now."
    end

    def activate!(replacement)
      replacement.activate!(frozen_by: @frozen_by)
    end

    def canceled_as_lost_or_stolen?
      @stripe_card.canceled? && CANCEL_FIRST_REASONS.include?(@stripe_card.cancellation_reason)
    end

    def validate_shipping_address!
      missing = REQUIRED_SHIPPING_FIELDS.select { |field| @shipping_address[field].blank? }
      if missing.any?
        raise InvalidShippingAddressError, "Shipping address is missing #{missing.map { |field| field.to_s.humanize(capitalize: false) }.to_sentence}."
      end

      unless ISO3166::Country["US"].subdivisions.key?(@shipping_address[:state].upcase)
        raise InvalidShippingAddressError, "#{@shipping_address[:state]} is not a US state."
      end
    end

    def shipping_attrs
      return {} unless @stripe_card.physical?

      {
        stripe_shipping_name: @shipping_address[:name],
        stripe_shipping_address_line1: @shipping_address[:line1],
        stripe_shipping_address_line2: @shipping_address[:line2],
        stripe_shipping_address_city: @shipping_address[:city],
        stripe_shipping_address_state: @shipping_address[:state].upcase,
        stripe_shipping_address_postal_code: @shipping_address[:postal_code],
        stripe_shipping_address_country: "US",
        stripe_card_personalization_design_id:,
      }
    end

    def stripe_card_personalization_design_id
      StripeCard::PersonalizationDesign.available.find_by(id: @stripe_card.stripe_card_personalization_design_id)&.id ||
        StripeCard::PersonalizationDesign.default&.id
    end

  end
end
