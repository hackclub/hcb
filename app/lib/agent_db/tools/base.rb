# frozen_string_literal: true

module AgentDb
  module Tools
    class Base < McpService::Tools::Base
      class << self
        def call(server_context:, **arguments)
          super
        rescue AgentDb::Query::Rejected => e
          error_response(e.message)
        end

        private

        # Asked on every call: a person who was an admin a minute ago isn't
        # necessarily one now. Only staff for now; the member tier is built
        # and tested but not offered to anyone yet.
        def tier!(context)
          tier = AgentDb.tier_for(context.user)
          return tier if AgentDb::Tools::OPEN_TIERS.include?(tier)

          raise AgentDb::Query::Rejected, "HCB's data tables are only available to HCB staff for now. If you're staff, turn off \"pretend not to be an admin\" in HCB."
        end

        def logged(context, tool:, tier:, **details)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          result = yield
          Tools.log(context, tool:, tier:, started:, result: (result if result.is_a?(AgentDb::Query::Result)), **details)
          result
        rescue AgentDb::Query::Rejected => e
          Tools.log(context, tool:, tier:, started:, error: e.message, **details)
          raise
        end

      end

    end
  end
end
