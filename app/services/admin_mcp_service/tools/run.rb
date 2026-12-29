# frozen_string_literal: true

module AdminMcpService
  module Tools
    class Run < Base
      tool_name "run"
      description <<~DESC.squish
        Execute a single step or multi-step declarative Plan Mode pipeline against HCB behind one unified server-side gate.
        Read ops (`fetch`, `search`, `aggregate`, `history`, `triage_queue`) execute immediately and support step-chaining
        (`$step_id.ids`, `$step_id.record.db_id`). Write/reveal ops (`action`, `reveal_sensitive`) pass through HCB's
        policy gate (R8 pretend mode, R6 per-action/record rules, R7 sensitive data, A2 reversible vs approval):
        allowed internal/reversible actions run immediately with 1-click undo; everything else returns an HCB approval URL
        (supporting A7 independent batches and A8 dependent plans like `$step1.db_id`).
      DESC

      input_schema(
        properties: {
          steps: {
            type: "array",
            description: "Ordered list of 1..25 declarative steps. Each step has `op` (fetch|search|aggregate|history|triage_queue|action|reveal_sensitive), optional `step_id`, `depends_on`, `atomic_group`, and op-specific parameters.",
            items: {
              type: "object",
              properties: {
                step_id: { type: "string" },
                op: { type: "string", enum: %w[fetch search aggregate history triage_queue action reveal_sensitive] },
                resource: { type: "string" },
                id: { type: "string" },
                lens: { type: "string", enum: %w[summary detail review_context] },
                query: { type: "string" },
                resources: { type: "array", items: { type: "string" } },
                where: {},
                joins: { type: "array", items: { type: "string" } },
                group_by: { type: "array" },
                metrics: { type: "array" },
                order_by: { type: "object" },
                limit: { type: "integer" },
                offset: { type: "integer" },
                event: { type: "string" },
                changed_field: { type: "string" },
                action: { type: "string" },
                params: { type: "object" },
                fields: { type: "array", items: { type: "string" } },
                depends_on: { type: "string" },
                atomic_group: { type: "string" }
              },
              required: ["op"]
            }
          },
          reason: {
            type: "string",
            description: "Required whenever the plan contains any `action` or `reveal_sensitive` step. Shown to the human approver separately from HCB facts (A5)."
          },
          idempotency_key: {
            type: "string",
            description: "Reuse this key on retries. Without a key, identical write plans on this connection replay the original request. Supply a new unique key for an intentional repeat."
          },
          intent: {
            type: "string",
            description: "Optional brief description of what you are trying to accomplish (for L3 usage telemetry)."
          }
        },
        required: ["steps"]
      )

      class << self
        private

        def perform(context, steps:, reason: nil, idempotency_key: nil, intent: nil)
          PlanExecutor.new(context:).execute(steps:, reason:, idempotency_key:)
        end

      end

    end
  end
end
