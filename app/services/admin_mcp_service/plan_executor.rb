# frozen_string_literal: true

module AdminMcpService
  # Orchestrates a single or multi-step declarative Plan Mode execution behind the `run` tool.
  #
  # Unified Gate design:
  # - Read steps (`fetch`, `search`, `aggregate`, `history`, `triage_queue`) execute synchronously
  #   through QueryEngine, with cross-step variable substitution (`$step1.ids`, `$step1.record.db_id`).
  # - Action / reveal steps (`action`, `reveal_sensitive`) flow through HCB's unified Gate:
  #   1. A17 idempotency check
  #   2. A15 prohibited action check
  #   3. R8 pretend-mode & R6 per-action policy + record scope check
  #   4. A2 baseline (internal & reversible vs human approval required)
  #   - If ALL action steps are `allow` → auto-executes synchronously, writes full audit trail (A13),
  #     and returns results + 1-click undo URL (A16).
  #   - If ANY action step requires approval → bundles all action steps in the plan into ONE
  #     AdminMcp::Request (supporting A7 independent batches and A8 dependent plans) and returns
  #     the standalone HCB approval link (W2, A4–A11).
  class PlanExecutor
    READ_OPS = %w[fetch search aggregate history triage_queue].freeze
    WRITE_OPS = %w[action reveal_sensitive].freeze

    def initialize(context:)
      @context = context
      @query_engine = QueryEngine.new(context:)
      @action_executor = ActionExecutor.new
    end

    def execute(steps:, reason: nil, idempotency_key: nil)
      steps = Array(steps).map { |s| s.is_a?(Hash) ? s.deep_stringify_keys : {} }
      raise Errors::InvalidPlan, "`steps` must be a non-empty array of step objects." if steps.empty?
      raise Errors::InvalidPlan, "Maximum 25 steps per plan." if steps.size > 25

      return execute_plan(steps, reason:) unless steps.any? { |s| WRITE_OPS.include?(s["op"].to_s.downcase) }

      # Stable across key order, retry explanations and client reconnects to the same connection.
      # Identical intentional repeats need a new explicit key.
      fingerprint = Digest::SHA256.hexdigest(JSON.generate(canonical_input(steps)))
      key = idempotency_key.to_s.presence || "automatic:#{fingerprint}"
      @context.connection.with_lock do
        raise Errors::NotAuthorized, "Connection no longer active." unless @context.connection.active?

        existing = @context.connection.requests.find_by(idempotency_key: key)
        if existing
          unless existing.steps.first&.dig("plan_fingerprint") == fingerprint
            raise Errors::InvalidPlan, "This key already belongs to a different plan. Use a new key."
          end

          next serialize_request_response(existing, idempotent_replay: true)
        end
        execute_plan(steps, reason:, idempotency_key: key, fingerprint:)
      end
    end

    def execute_plan(steps, reason:, idempotency_key: nil, fingerprint: nil)
      seen = []
      read_outputs = {}
      read_results = []
      pending_action_steps = []

      steps.each_with_index do |raw_step, idx|
        step_id = raw_step["step_id"].presence || "step_#{idx + 1}"
        unless step_id.is_a?(String) && !seen.include?(step_id)
          raise Errors::InvalidPlan, "Step names must be unique strings."
        end

        seen << step_id
        op = raw_step["op"].to_s.downcase
        step = substitute_read_refs(raw_step, read_outputs)

        if READ_OPS.include?(op)
          result = case op
                   when "fetch" then @query_engine.execute_fetch(step)
                   when "search" then @query_engine.execute_search(step)
                   when "aggregate" then @query_engine.execute_aggregate(step)
                   when "history" then @query_engine.execute_history(step)
                   when "triage_queue" then @query_engine.execute_triage_queue(step)
                   end

          read_outputs[step_id] = result
          read_results << { step_id:, op:, status: "completed", data: result }
        elsif WRITE_OPS.include?(op)
          action_name = op == "reveal_sensitive" ? "reveal_sensitive" : step["action"].to_s
          params = if op == "reveal_sensitive"
                     { "resource" => step["resource"], "id" => step["id"], "fields" => Array(step["fields"]) }
                   else
                     (step["params"] || {}).deep_stringify_keys
                   end

          dependency = step["depends_on"]
          if dependency.present? && pending_action_steps.none? { |prior| prior[:step_id] == dependency }
            raise Errors::InvalidPlan, "A dependency must name an earlier action."
          end

          params.each_value do |value|
            ref = value.match(ActionExecutor::STEP_REF_REGEX) if value.is_a?(String)
            if ref && ref[1] != dependency
              raise Errors::InvalidPlan, "Declare depends_on for references to earlier actions."
            end
          end

          pending_action_steps << {
            step_id:,
            action_name:,
            params:,
            depends_on: step["depends_on"],
            atomic_group: step["atomic_group"]
          }
        else
          raise Errors::InvalidPlan, "Unknown step op '#{op}'. Allowed: #{(READ_OPS + WRITE_OPS).join(', ')}."
        end
      end

      # Pure read plan — return immediately!
      if pending_action_steps.empty?
        return {
          status: "completed",
          effective_role: @context.effective_role,
          record_scoped: @context.connection.record_scoped?,
          results: read_results
        }
      end

      # Action/reveal steps require an explicit agent reason (A5)
      if reason.to_s.strip.blank?
        raise Errors::InvalidPlan, "A `reason` explaining why the agent is requesting these actions is required (A5)."
      end

      # Run every action step through HCB's unified Gate (A15 -> R6 -> A2 -> Authz)
      requires_human_approval = false
      previewed_steps = []

      pending_action_steps.each do |as|
        action_def = ActionRegistry.find!(as[:action_name])

        if action_def.prohibited?
          raise Errors::ProhibitedAction, "Action '#{action_def.name}' is strictly prohibited by HCB Admin MCP (A15): #{action_def.description}"
        end

        policy_mode = @context.connection.effective_policy_for(action_def.name)
        if policy_mode == "block"
          raise Errors::NotAuthorized, "Action '#{action_def.name}' is blocked by this agent connection's policy settings (R6)."
        end

        # Verify the agent's effective user is allowed to take/request this action in HCB (R8 + R3)
        step_stub = { "action" => action_def.name, "params" => as[:params] }
        unless @action_executor.send(:can_actor_execute_step?, step_stub, actor: @context.effective_user, connection: @context.connection, allow_unresolved_refs: true)
          raise Errors::NotAuthorized, "Your current effective role (#{@context.effective_role}) or record scope (R6/R8) does not permit '#{action_def.name}'."
        end

        requires_human_approval = true if policy_mode == "require_approval"

        previewed_steps << @action_executor.preview_step(
          step_id: as[:step_id],
          action_name: action_def.name,
          params: as[:params],
          depends_on: as[:depends_on],
          atomic_group: as[:atomic_group],
          context: @context
        )
      end

      previewed_steps.first["plan_fingerprint"] = fingerprint
      risk = RiskEvaluator.evaluate(steps: previewed_steps, user: @context.real_user)

      request = AdminMcp::Request.create!(
        connection: @context.connection,
        requester: @context.real_user,
        idempotency_key: idempotency_key.presence,
        status: "pending",
        requires_approval: requires_human_approval,
        auto_executed: !requires_human_approval,
        agent_reason: reason.to_s.strip,
        risk_level: risk[:level],
        risk_reasons: risk[:reasons],
        steps: previewed_steps
      )

      if !requires_human_approval
        # Internal & reversible and allowed by R6 -> auto-execute synchronously!
        @action_executor.execute_request!(request, approver: @context.effective_user, auto_executed: true)
      end

      resp = serialize_request_response(request, idempotent_replay: false)
      resp[:read_results] = read_results if read_results.any?
      resp
    end

    private :execute_plan

    def serialize_request_response(request, idempotent_replay: false)
      base = @context.base_url
      {
        status: request.pending? ? "approval_required" : request.status,
        idempotent_replay:,
        request_uid: request.request_uid,
        requires_approval: request.requires_approval?,
        auto_executed: request.auto_executed?,
        risk_level: request.risk_level,
        risk_reasons: request.risk_reasons,
        agent_reason: request.agent_reason,
        approval_url: "#{base}/admin/mcp/requests/#{request.request_uid}",
        undo_url: request.undoable? ? "#{base}/admin/mcp/requests/#{request.request_uid}" : nil,
        decision_note: request.decision_note,
        approved_by: request.approver&.name,
        approved_at: request.approved_at&.iso8601,
        executed_at: request.executed_at&.iso8601,
        steps: request.steps.map do |s|
          {
            step_id: s["step_id"],
            action: s["action"],
            status: s["status"],
            summary: s["live_target_summary"],
            depends_on: s["depends_on"],
            atomic_group: s["atomic_group"],
            result: visible_result(request, s),
            error: s["error"],
            undone_at: s["undone_at"]
          }.compact
        end
      }.compact
    end

    private

    def canonical_input(value)
      case value
      when Hash then value.sort.to_h.transform_values { |v| canonical_input(v) }
      when Array then value.map { |v| canonical_input(v) }
      else value
      end
    end

    # Store only grant metadata. Re-check the viewer, connection and grant on every poll.
    def visible_result(request, step)
      result = step["result"]
      return result unless step["action"] == "reveal_sensitive" && result

      metadata = result.except("revealed_fields")
      grant = request.sensitive_grants.active.find_by(id: result["grant_id"], connection: @context.connection, approver: @context.real_user)
      return metadata unless grant && @context.connection.active?

      resource = ResourceRegistry.find!(result.fetch("resource"))
      record = ResourceRegistry.authorized_relation(resource, @context).find_by(id: grant.record_id)
      return metadata unless record && record.model_name.name == grant.record_type && @context.connection.allows_record_scope?(record)

      values = grant.fields.each_with_object({}) do |field, data|
        next unless FieldClassifier.classify(record.class, field, policy_class: resource.policy_class) == :sensitive
        next unless FieldClassifier.viewer_may_see_sensitive?(context: @context, record:, field_name: field, policy_class: resource.policy_class)

        data[field] = record.public_send(field)
      end
      metadata.merge("revealed_fields" => values)
    end

    # Resolves `$step_id.ids`, `$step_id.record.db_id`, etc. from earlier READ steps in the same `run` call.
    def substitute_read_refs(obj, read_outputs)
      case obj
      when Hash
        obj.transform_values { |v| substitute_read_refs(v, read_outputs) }
      when Array
        obj.map { |v| substitute_read_refs(v, read_outputs) }
      when String
        return obj unless obj.start_with?("$")

        parts = obj.delete_prefix("$").split(".")
        step_key = parts.shift
        return obj unless read_outputs.key?(step_key) # Leave action-to-action refs ($step1.db_id) for ActionExecutor!

        resolve_path(read_outputs[step_key], parts)
      else
        obj
      end
    end

    def resolve_path(data, parts)
      return data if parts.empty?

      key = parts.first
      rest = parts[1..]

      # Convenience shorthand: $step1.ids -> array of db_ids from a fetch list
      if key == "ids" && data.is_a?(Hash) && data[:records].is_a?(Array)
        return data[:records].map { |r| r[:db_id] || r["db_id"] }
      end

      next_val = if data.is_a?(Hash)
                   data[key.to_sym] || data[key.to_s]
                 elsif data.is_a?(Array) && key.match?(/\A\d+\z/)
                   data[key.to_i]
                 end

      return nil if next_val.nil?

      resolve_path(next_val, rest)
    end

  end
end
