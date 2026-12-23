# frozen_string_literal: true

module SearchService
  class Engine
    class Events
      include DynamicFilters

      def initialize(query, user, context)
        @query = query
        @user = user
        @search_everything = Authz.for(user).allowed_to?(:search_everything?, :staff)
        @context = context
      end

      def run
        if @context[:user_id] && @query["types"].length == 1
          events = User.find(@context[:user_id]).events
        elsif @search_everything
          events = Event
        else
          events = @user.events
        end
        @query["conditions"]&.each do |condition|
          case condition[:property]
          when "date"
            value = Chronic.parse(condition[:value], context: :past)
            events = filter_by_column(events, :created_at, condition[:operator], value)
          end
        end
        events = events.search_name(@query["query"])
        return events.with_attached_logo.first(20)
      end

    end

  end
end
