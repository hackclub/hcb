# frozen_string_literal: true

module AdminMcp
  module ActionBatch
    RISK_RANK = { "routine" => 0, "elevated" => 1, "high" => 2 }.freeze

    module_function

    def request!(connection:, actions:, reason:, idempotency_key:)
      if actions.any? { |action| ActionRegistry.classify(action.with_indifferent_access.fetch(:action_name)) == :prohibited }
        raise Authz::Forbidden
      end

      connection.with_lock do
        raise Authz::Forbidden if connection.revoked_at?

        existing = connection.approval_batches.find_by(idempotency_key:)
        if existing
          raise ArgumentError, "Idempotency key already used" unless existing.action?

          return existing
        end

        context = Context.new(connection:)
        batch = connection.approval_batches.build(requested_by_user: context.user, idempotency_key:, agent_reason: reason)
        raise ArgumentError, "At least one action is required" if actions.empty?

        needs_approval = actions.each_with_index.map { |action, position| build_item!(batch, context, action, position) }.include?("require_approval")
        batch.risk_level = batch.items.map(&:risk_level).max_by { |risk| RISK_RANK.fetch(risk) }
        batch.risk_reasons = batch.items.flat_map(&:risk_reasons).uniq
        batch.save!
        execute_items!(batch, actor: context.effective_user) unless needs_approval
        batch
      end
    end

    def build_item!(batch, context, action, position)
      action = action.with_indifferent_access
      name = action.fetch(:action_name)
      policy = context.effective_action_policy(name, ActionRegistry.classify(name))
      raise Authz::Forbidden if policy == "block"

      target = ActionRegistry.resolve_target(name, action[:target_type], action[:target_id])
      parameters = ActionRegistry.parameters_for(name, action.fetch(:parameters, {}))
      ActionRegistry.enforce_scope!(context, name, target, parameters)
      ActionRegistry.authorize!(name, target, parameters, user: context.effective_user)
      facts = ActionRegistry.facts(name, target, parameters)
      risk = ActionRegistry.classify_risk(action_name: name, parameters: facts, user: context.user)
      batch.items.build(
        **risk, position:, action_name: name, target_type: target&.class&.name, target_id: target&.id,
                depends_on_position: action[:depends_on_index], parameters: parameters.merge("reviewed_facts" => facts),
                summary: ActionRegistry.summarize_item(action_name: name, target:, parameters:)
      )
      policy
    end

    def payload(batch)
      {
        batch_id: batch.id, status: batch.status, approval_url: "/admin/mcp/approvals/#{batch.id}",
        risk_level: batch.risk_level, risk_reasons: batch.risk_reasons,
        rejection_reason: batch.rejection_reason, decided_at: batch.decided_at,
        items: batch.items.order(:position).map do |item|
          item.as_json(only: %i[id position action_name target_type target_id depends_on_position summary status risk_level risk_reasons result error_message])
        end,
      }
    end

    def can_review?(batch, user, all: true)
      return false if user.locked?

      matches = batch.items.map do |item|
        review_target!(batch, item, user)
        true
      rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ArgumentError, KeyError
        false
      end
      matches.any? && (all ? matches.all? : matches.any?)
    end

    def review_target!(batch, item, user)
      if batch.sensitive_data?
        target = Records.find!(item.parameters.fetch("record_type"), item.target_id)
        context = Context.new(connection: batch.connection, user:)
        if item.target_type != target.class.name || !Records.readable?(target, context:) ||
           !item.parameters.fetch("fields").all? { |field| SensitiveFields.visible?(target, field, context:) }
          raise Authz::Forbidden
        end

      else
        parameters = item.parameters.except("reviewed_facts")
        target = ActionRegistry.resolve_target(item.action_name, item.target_type, item.target_id)
        ActionRegistry.enforce_scope!(Context.new(connection: batch.connection), item.action_name, target, parameters)
        ActionRegistry.authorize!(item.action_name, target, parameters, user:)
      end
      target
    end

    def approve!(batch, user:)
      decide!(batch) do
        raise Authz::Forbidden unless can_review?(batch, user, all: false)

        if batch.sensitive_data?
          item = batch.items.sole
          review_target!(batch, item, batch.connection.user)
          item.update!(status: :succeeded, executed_at: Time.current)
          batch.update!(status: :approved, approved_by_user: user, decided_at: Time.current)
        else
          execute_items!(batch, actor: user, approved_by: user)
        end
      end
    end

    def reject!(batch, user:, reason:)
      decide!(batch) do
        raise Authz::Forbidden unless can_review?(batch, user)

        batch.items.pending.update_all(status: "rejected", updated_at: Time.current)
        batch.update!(status: :rejected, rejection_reason: reason, decided_at: Time.current)
      end
    end

    def decide!(batch)
      batch.connection.with_lock do
        batch.reload
        raise ArgumentError, "This request is no longer pending" unless batch.pending? && !batch.connection.revoked_at?

        yield
      end
    end

    def execute_items!(batch, actor:, approved_by: nil)
      statuses = {}
      batch.items.order(:position).each do |item|
        if item.depends_on_position && statuses[item.depends_on_position] != "succeeded"
          item.update!(status: :skipped_dependency, error_message: "The prerequisite action did not succeed")
        else
          execute_item!(batch, item, actor:, approved_by:)
        end
        statuses[item.position] = item.result["outcome"] == "deferred_external_provider" ? "deferred" : item.status
      end
      completed = statuses.values.count { |status| status.in?(%w[succeeded deferred]) }
      status = if completed == statuses.size
                 :approved
               elsif completed.positive?
                 :partially_failed
               else
                 :failed
               end
      batch.update!(status:, approved_by_user: approved_by, decided_at: Time.current)
    end

    def execute_item!(batch, item, actor:, approved_by:)
      ApprovalItem.transaction(requires_new: true) do
        target = ActionRegistry.resolve_target(item.action_name, item.target_type, item.target_id)
        result = ActionRegistry.execute_action!(
          action_name: item.action_name, target:, parameters: item.parameters.except("reviewed_facts"),
          acting_user: actor, connection: batch.connection, approved_by:, approval_item: item, agent_reason: batch.agent_reason
        )
        item.update!(status: :succeeded, result:, executed_at: Time.current)
      end
    rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, AASM::InvalidTransition, ArgumentError, KeyError => error
      message = case error
                when Authz::NotAuthorized then "Authorization no longer permits this action"
                when ActiveRecord::RecordNotFound then "A required record is no longer available"
                when ArgumentError then error.message
                else "The action's preconditions were not met"
                end
      item.update!(status: :failed, error_message: message, executed_at: Time.current)
    rescue => error
      Rails.error.report(error, handled: true)
      item.update!(status: :failed, error_message: "HCB could not complete this action", executed_at: Time.current)
    end

  end
end
