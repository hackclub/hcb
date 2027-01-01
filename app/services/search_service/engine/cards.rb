# frozen_string_literal: true

module SearchService
  class Engine
    class Cards
      include DynamicFilters

      def initialize(query, user, context)
        @query = query
        @user = user
        @search_everything = Authz.for(user).allowed_to?(:search_everything?, :staff)
        @context = context
      end

      def run
        if @search_everything
          cards = StripeCard.joins(stripe_cardholder: :user)
        else
          cards = StripeCard.where(event: @user.events).joins(stripe_cardholder: :user)
        end
        @query["conditions"]&.each do |condition|
          case condition[:property]
          when "date"
            value = Chronic.parse(condition[:value], context: :past)
            cards = filter_by_day(cards, :created_at, condition[:operator], value)
          end
        end
        cards = cards.where(
          "users.full_name ILIKE :query OR users.email ILIKE :query OR stripe_cards.last4 ILIKE :query",
          query: "%#{User.sanitize_sql_like(@query['query'])}%"
        ).order("stripe_cards.created_at desc")
        cards = cards.where("users.id = ?", @context[:user_id]) if @context[:user_id]
        cards = cards.where("event_id = ?", @context[:event_id]) if @context[:event_id]
        return cards
      end

    end

  end
end
