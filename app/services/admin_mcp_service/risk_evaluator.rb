# frozen_string_literal: true

module AdminMcpService
  # A9: Predictable, deterministic risk classification so riskier actions look
  # unmistakably different from routine ones on the HCB approval page.
  module RiskEvaluator
    HIGH_VALUE_CENTS = 50_000 # $500+
    LARGE_BATCH_COUNT = 5

    MONEY_ACTIONS = %w[create_disbursement approve_disbursement approve_ach_transfer].freeze

    module_function

    def evaluate(steps:, user:)
      reasons = []
      level = "low"

      raise_level = ->(new_level, reason) do
        reasons << reason
        order = { "low" => 0, "elevated" => 1, "high" => 2 }
        level = new_level if order[new_level] > order[level]
      end

      if steps.size >= LARGE_BATCH_COUNT
        raise_level.call("high", "Large batch (#{steps.size} actions proposed together)")
      end

      has_dependencies = steps.any? { |s| s["depends_on"].present? }
      has_money = steps.any? { |s| MONEY_ACTIONS.include?(s["action"]) }
      if has_dependencies && has_money
        raise_level.call("high", "Multi-step dependent plan includes money movement (A8)")
      end

      steps.each do |step|
        action = step["action"].to_s
        params = step["params"] || {}

        if MONEY_ACTIONS.include?(action)
          amount_cents = resolve_amount_cents(action, params, step)
          if amount_cents >= HIGH_VALUE_CENTS
            raise_level.call("high", "High-value money movement ($#{'%.2f' % (amount_cents / 100.0)}) via #{action}")
          else
            raise_level.call("elevated", "Money movement ($#{'%.2f' % (amount_cents / 100.0)}) via #{action}")
          end

          if action == "create_disbursement" && first_transfer_between_orgs?(params)
            raise_level.call("elevated", "First transfer ever between these two organizations")
          end
        elsif action == "reveal_sensitive"
          fields = Array(params["fields"]).join(", ")
          raise_level.call("elevated", "Reveals sensitive data (#{fields}) on #{params['resource']} ##{params['id']}")
        elsif action == "toggle_event_freeze"
          raise_level.call("high", "Changes organization financial freeze status")
        end

        if first_time_for_user?(user, action)
          raise_level.call("elevated", "First time #{user.name} has requested/approved '#{action}' via Admin MCP")
        end
      end

      { level:, reasons: reasons.uniq }
    end

    def resolve_amount_cents(action, params, step)
      return params["amount_cents"].to_i if params["amount_cents"].present?
      return step.dig("before_snapshot", "amount_cents").to_i if step.dig("before_snapshot", "amount_cents").present?

      if action == "approve_disbursement" && params["id"].present?
        d = ResourceRegistry.resolve_record(Disbursement, params["id"])
        return d&.amount.to_i
      elsif action == "approve_ach_transfer" && params["id"].present?
        a = ResourceRegistry.resolve_record(AchTransfer, params["id"])
        return a&.amount.to_i
      end

      0
    end

    def first_transfer_between_orgs?(params)
      src = ResourceRegistry.resolve_record(Event, params["source_event_id"])
      dst = ResourceRegistry.resolve_record(Event, params["destination_event_id"])
      return false unless src && dst

      !Disbursement.exists?(source_event_id: src.id, event_id: dst.id)
    rescue StandardError
      false
    end

    def first_time_for_user?(user, action)
      return false unless user

      !AdminMcp::Request
        .where(status: "completed")
        .where("requester_id = ? OR approver_id = ?", user.id, user.id)
        .where("steps @> ?", [{ action: action }].to_json)
        .exists?
    rescue StandardError
      false
    end
  end
end
