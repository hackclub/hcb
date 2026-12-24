# frozen_string_literal: true

module StripeAuthorizationService
  module Webhook
    class HandleIssuingAuthorizationRequest
      attr_reader :declined_reason

      def initialize(stripe_event:)
        @stripe_event = stripe_event
      end

      def run
        approve?
      end

      def card
        @card ||= StripeCard.includes(:card_grant).find_by(stripe_id: stripe_card_id)
      end

      # Metadata to set on the authorization. This is returned as part of our
      # webhook response (rather than being set with a separate
      # `Stripe::Issuing::Authorization.update` API call) so that we don't eat
      # into Stripe's 2 second window for responding to authorization requests.
      #
      # Stripe casts all metadata values to strings, so we do it ourselves to
      # keep the response body valid.
      def metadata
        {
          current_balance_available: card_balance_available,
          declined_reason:
        }.compact.transform_values(&:to_s)
      end

      private

      def auth
        @stripe_event[:data][:object]
      end

      def amount_cents
        auth[:pending_request][:amount]
      end

      def stripe_card_id
        auth[:card][:id]
      end

      def card_balance_available
        @card_balance_available ||= card.balance_available
      end

      def event
        card.event
      end

      def decline_with_reason!(reason)
        @declined_reason = reason

        false
      end

      def cash_withdrawal?
        StripeAuthorizationService::CASH_WITHDRAWAL_CATEGORY_CODES.include?(auth[:merchant_data][:category_code])
      end

      def approve?
        return decline_with_reason!("event_frozen") if event.financially_frozen?

        if forbidden_merchant? && !Authz.for(card.user).allowed_to?(:buy_from_blocked_merchants?, card) && !Flipper.enabled?(:allowlist_for_blocked_merchants, card.user)
          AdminMailer
            .with(stripe_card: card, merchant_category:)
            .blocked_authorization
            .deliver_later

          return decline_with_reason!("merchant_not_allowed_globally")
        end

        return decline_with_reason!("merchant_not_allowed") unless merchant_allowed?

        return decline_with_reason!("inadequate_balance") if card_balance_available < amount_cents

        if cash_withdrawal?
          unless card.cash_withdrawal_enabled?
            return decline_with_reason!("cash_withdrawals_not_allowed")
          end

          if amount_cents > 500_00 && !Flipper.enabled?(:allow_large_cash_withdrawals_2026_07_15, card.user)
            return decline_with_reason!("exceeds_approval_amount_limit")
          end
        end

        return decline_with_reason!("user_cards_locked") if card.user.cards_locked? && event.plan.card_lockable?
        # A member locked out of the organization for not enabling two-factor
        # authentication can't spend its money either.
        return decline_with_reason!("two_factor_authentication_required") if event.two_factor_authentication_overdue_for?(card.user)

        true
      end

      def merchant_category
        auth[:merchant_data][:category]
      end

      def merchant_network_id
        auth[:merchant_data][:network_id]
      end

      def merchant_name
        auth[:merchant_data][:name]
      end

      def forbidden_merchant?
        # Explicitly blocked network IDs and name prefixes (e.g. fraud) can
        # never be allowlisted.
        return true if StripeAuthorizationService::FORBIDDEN_MERCHANT_NETWORK_IDS.include?(merchant_network_id)
        return true if StripeAuthorizationService.forbidden_merchant_name?(merchant_name)

        StripeAuthorizationService::FORBIDDEN_MERCHANT_CATEGORIES.include?(merchant_category) &&
          StripeAuthorizationService::ALLOWLISTED_MERCHANT_NETWORK_IDS.exclude?(merchant_network_id)
      end

      def merchant_allowed?
        disallowed_categories = card&.card_grant&.disallowed_categories
        disallowed_merchants = card&.card_grant&.disallowed_merchants

        return false if disallowed_categories&.include?(merchant_category)
        return false if disallowed_merchants&.include?(merchant_network_id)

        allowed_categories = card&.card_grant&.allowed_categories
        allowed_merchants = card&.card_grant&.allowed_merchants
        keyword_lock = card&.card_grant&.keyword_lock

        has_restrictions = allowed_categories.present? || allowed_merchants.present? || keyword_lock.present?
        return true unless has_restrictions

        return true if allowed_categories&.include?(merchant_category)
        return true if allowed_merchants&.include?(merchant_network_id)
        return true if keyword_lock.present? && keyword_lock_matches?(keyword_lock)

        false # decline transaction if none of the above match
      end

      # Patterns saved before they were validated may not compile, and a valid
      # one can still hit `Regexp.timeout`. Neither counts as a match.
      def keyword_lock_matches?(keyword_lock)
        Regexp.new(keyword_lock).match?(merchant_name)
      rescue RegexpError => e # includes Regexp::TimeoutError
        Rails.error.report(e, handled: true, context: { card_grant_id: card.card_grant.id })

        false
      end

    end
  end
end
