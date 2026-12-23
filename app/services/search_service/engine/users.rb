# frozen_string_literal: true

module SearchService
  class Engine
    class Users
      include DynamicFilters

      def initialize(query, user, context)
        @query = query
        @user = user
        @search_everything = Authz.for(user).allowed_to?(:search_everything?, :staff)
        @context = context
      end

      def run
        if @context[:event_id] && @query["types"].length == 1
          users = Event.find(@context[:event_id]).users.where.not(full_name: nil)
        elsif @search_everything
          users = User.where.not(full_name: nil)
        else
          users = User.where(id: OrganizerPosition.where(event_id: @user.events.select(:id)).select(:user_id))
        end
        @query["conditions"]&.each do |condition|
          case condition[:property]
          when "date"
            value = Chronic.parse(condition[:value], context: :past)
            users = filter_by_column(users, :created_at, condition[:operator], value)
          end
        end
        users = users.search_name(@query["query"])
        return users
      end

    end

  end
end
