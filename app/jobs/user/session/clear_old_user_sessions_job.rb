# frozen_string_literal: true

class User
  class Session
    class ClearOldUserSessionsJob < ApplicationJob
      queue_as :low

      def perform
        User::Session.expired
                     .where("created_at < ?", 18.months.ago)
                     .where("ip IS NOT NULL OR latitude IS NOT NULL OR longitude IS NOT NULL OR user_agent IS NOT NULL")
                     .in_batches(of: 1_000)
                     .update_all(ip: nil, latitude: nil, longitude: nil, user_agent: nil)
      end

    end

  end

end
