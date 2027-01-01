# frozen_string_literal: true

module Api
  module V5
    # Counts requests in fixed windows. A request with a token counts for its
    # authorization and for its user, so that more tokens don't mean more requests.
    # One without counts for its IP address.
    module RateLimiter
      # [how many, in how many seconds]. Published: lowering one breaks clients.
      LIMITS = {
        read: { authorization: [240, 60], user: [480, 60], ip: [60, 60] },
        list: { authorization: [120, 60], user: [240, 60], ip: [30, 60] },
        write: { authorization: [60, 60], user: [120, 60] },
        money: { authorization: [10, 60], user: [20, 60] },
        upload: { authorization: [60, 600], user: [60, 600] },
        export: { authorization: [5, 3600], user: [10, 3600] },
        # Searching and describing operations over MCP
        mcp_meta: { authorization: [120, 60] },
      }.transform_values(&:freeze).freeze

      module_function

      def check!(rate_class:, authorization:, user:, ip:)
        limits = LIMITS.fetch(rate_class)
        callers = authorization ? { authorization: authorization.id, user: user.id } : { ip: }

        waits = callers.filter_map do |kind, id|
          limit, window = limits[kind] || (kind == :ip ? limits.fetch(:user) : next)
          wait_for("v5:rl:#{rate_class}:#{kind}:#{id}", limit, window)
        end
        return if waits.empty?

        Appsignal.increment_counter("v5_rate_limited", 1, rate_class:)
        raise Api::V5::Error.rate_limited(retry_after: waits.max, anonymous: authorization.nil?)
      end

      # Seconds until the window ends, or nil when the caller is within the limit.
      def wait_for(key, limit, window)
        now = Time.current.to_i
        started = now - (now % window)
        count = Rails.cache.increment("#{key}:#{started}", 1, expires_in: window * 2)

        # No count means the cache is down. Rack::Attack still limits everyone.
        started + window - now if count && count > limit
      end
    end
  end
end
