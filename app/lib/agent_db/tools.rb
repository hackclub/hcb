# frozen_string_literal: true

module AgentDb
  # The MCP tools over the agents database. Not in McpService::Server::TOOLS
  # yet: who gets them, and behind which sign-in, is still to be decided.
  module Tools
    ALL = [Tools::Describe, Tools::Query, Tools::RefreshRecord].freeze

    # Who the tools answer today.
    OPEN_TIERS = %i[admin auditor].freeze

    # Every call, kept so people can see how agents use the tables and what
    # they couldn't get.
    def self.log(context, tool:, tier:, started:, goal: nil, sql: nil, result: nil, error: nil)
      values = {
        user_id: context.user&.id, api_token_id: context.token&.id, tier: tier.to_s, tool:, goal:, sql:,
        row_count: result&.rows&.size, truncated: result&.truncated,
        duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round, error:,
      }
      Connection.loader do |db|
        db.execute("INSERT INTO #{META_SCHEMA}.query_log (#{values.keys.join(", ")}) VALUES (#{values.values.map { |value| db.quote(value) }.join(", ")})")
      end
    rescue => e
      Rails.error.report(e, handled: true)
    end
  end
end
