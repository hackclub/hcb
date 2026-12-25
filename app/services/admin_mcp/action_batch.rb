# frozen_string_literal: true

module AdminMcp
  module ActionBatch
    class IdempotencyConflict < ArgumentError; end

    RISK_RANK = { "routine" => 0, "elevated" => 1, "high" => 2 }.freeze
    STEP_REFERENCE = /\A\$step\.(0|[1-9]\d*)\.(id|target_id)\z/

    module_function

    def request!(connection:, actions:, reason:, idempotency_key:)
      if actions.any? { |action| ActionRegistry.classify(action.with_indifferent_access.fetch(:action_name)) == :prohibited }
        raise Authz::Forbidden
      end

      fingerprint = Digest::SHA256.hexdigest(canonical_request({ actions:, reason: }.deep_stringify_keys).to_json)
      connection.with_lock do
        raise Authz::Forbidden if connection.revoked_at?

        existing = connection.approval_batches.find_by(idempotency_key:)
        if existing
          raise Authz::Forbidden if connection.effective_pretend_not_admin?

          unless existing.action? && existing.items.find_by(position: 0)&.parameters&.fetch("request_fingerprint", nil) == fingerprint
            raise IdempotencyConflict, "Idempotency key already used for another request"
          end

          return existing
        end

        context = Context.new(connection:)
        batch = connection.approval_batches.build(requested_by_user: context.user, idempotency_key:, agent_reason: reason)
        raise ArgumentError, "At least one action is required" if actions.empty?

        needs_approval = actions.each_with_index.map { |action, position| build_item!(batch, context, action, position) }.include?("require_approval")
        prepare_funding_plans!(batch, context)
        batch.items.first.parameters["request_fingerprint"] = fingerprint
        batch.risk_level = batch.items.map(&:risk_level).max_by { |risk| RISK_RANK.fetch(risk) }
        batch.risk_reasons = batch.items.flat_map(&:risk_reasons).uniq
        batch.save!
        execute_items!(batch, actor: context.effective_user) unless needs_approval
        batch
      end
    end

    def canonical_request(value)
      case value
      when Hash then value.sort.to_h.transform_values { |entry| canonical_request(entry) }
      when Array then value.map { |entry| canonical_request(entry) }
      else value
      end
    end

    def build_item!(batch, context, action, position)
      action = action.with_indifferent_access
      name = action.fetch(:action_name)
      policy = context.effective_action_policy(name, ActionRegistry.classify(name))
      raise Authz::Forbidden if policy == "block"

      parameters = ActionRegistry.parameters_for(name, action.fetch(:parameters, {}))
      references = step_references!(batch, name, action, parameters, position)
      if references.any?
        raise Authz::Forbidden unless context.staff_write? && context.connection.scoped_records.blank?

        policy = "require_approval"
      end

      target, destination = preview_targets(batch, name, action[:target_type], action[:target_id], references)
      ActionRegistry.enforce_scope!(context, name, target, parameters)
      ActionRegistry.authorize!(name, target, parameters, user: context.effective_user, destination:)
      facts = ActionRegistry.facts(name, target, parameters, destination:)
      risk = ActionRegistry.classify_risk(action_name: name, parameters: facts)
      batch.items.build(
        **risk, position:, action_name: name, target_type: target&.class&.name, target_id: target&.id,
                depends_on_position: action[:depends_on_index] || references.values.first&.first,
                parameters: parameters.merge("reviewed_facts" => facts, "step_references" => references,
                                             "pending_reason" => pending_reason(name, policy, references)),
                summary: ActionRegistry.summarize_item(action_name: name, target:, parameters:, destination:)
      )
      policy
    end

    def step_references!(batch, name, action, parameters, position)
      references = parameters.merge("target_id" => action[:target_id]).filter_map do |field, value|
        next unless value.is_a?(String) && value.start_with?("$step.")

        match = STEP_REFERENCE.match(value)
        step = match && match[1].to_i
        earlier = step && batch.items[step] if step && step < position
        supported = if field == "target_id"
                      action[:target_type].in?(%w[event Event]) && ActionRegistry::TARGETS.fetch(name).include?("Event")
                    else
                      name == "create_disbursement" && field.in?(%w[event_id destination_event_id]) &&
                        !(field == "event_id" && parameters["destination_event_id"])
                    end
        unless earlier&.action_name == "create_organization" && supported
          raise ArgumentError, "Invalid step output reference"
        end

        [field, [step, match[2]]]
      end.to_h
      positions = (references.values.map(&:first) + [action[:depends_on_index]]).compact.uniq
      raise ArgumentError, "Prerequisites must be earlier actions" unless positions.all? { |index| index.is_a?(Integer) && index.between?(0, position - 1) }

      references
    end

    def preview_targets(batch, name, type, id, references)
      previews = references.transform_values do |step, _field|
        prerequisite = batch.items.find { |item| item.position == step }
        Event.new(name: prerequisite.parameters.fetch("name"), is_public: false)
      end
      target = previews["target_id"] || ActionRegistry.resolve_target(name, type, id)
      [target, previews["destination_event_id"] || previews["event_id"]]
    end

    def requested_parameters(item)
      item.parameters.except("reviewed_facts", "step_references", "pending_reason", "request_fingerprint", ActionStatusVisibility::HISTORY_KEY)
    end

    def prepare_funding_plans!(batch, context)
      batch.items.select { |item| item.action_name == "create_disbursement" }.each do |funding|
        references = funding.parameters.fetch("step_references")
        reference = references["destination_event_id"] || references["event_id"]
        next unless reference

        creation = batch.items[reference.first]
        next if creation.parameters.key?("unfreeze")

        already_unfreezes = batch.items.any? do |item|
          item.position < funding.position && item.action_name == "unfreeze_organization" &&
            item.parameters.dig("step_references", "target_id", 0) == creation.position
        end
        next if already_unfreezes

        parameters = requested_parameters(creation).merge("unfreeze" => true)
        ActionRegistry.authorize!("create_organization", nil, parameters, user: context.effective_user)
        facts = ActionRegistry.facts("create_organization", nil, parameters)
        creation.assign_attributes(**ActionRegistry.classify_risk(action_name: creation.action_name, parameters: facts),
                                   parameters: creation.parameters.merge("unfreeze" => true, "reviewed_facts" => facts))
      end
    end

    def prerequisites(item)
      referenced = item.parameters.fetch("step_references", {}).values.map(&:first)
      ([item.depends_on_position].compact | referenced).sort
    end

    def funding_step(items, creation)
      items.find do |item|
        next unless item.action_name == "create_disbursement"

        references = item.parameters.fetch("step_references", {})
        (references["destination_event_id"] || references["event_id"])&.first == creation.position
      end
    end

    def pending_reason(name, policy, references)
      return unless policy == "require_approval"
      return "HCB requires approval for #{name}" if ActionRegistry.classify(name) == :requires_approval
      return "HCB requires approval to use an earlier action's output" if references.any?

      "Connection policy requires approval for #{name}"
    end

    def review_risk(batch, reviewer)
      return [batch.risk_level, batch.risk_reasons] unless batch.action? && batch.pending?

      risks = batch.items.map do |item|
        ActionRegistry.classify_risk(action_name: item.action_name, parameters: item.parameters.fetch("reviewed_facts"), user: reviewer)
      end
      [risks.pluck(:risk_level).max_by { |risk| RISK_RANK.fetch(risk) }, risks.flat_map { |risk| risk.fetch(:risk_reasons) }.uniq]
    end

    def payload(batch, context:)
      items = batch.items.order(:position).map do |item|
        reasons = if item.pending?
                    item.parameters["pending_reason"] || (batch.sensitive_data? ? "HCB requires approval to share sensitive data" : "Waiting for a reviewer to approve the batch")
                  end
        item.as_json(only: %i[id position action_name target_type target_id depends_on_position summary status risk_level risk_reasons result error_message])
            .merge("status" => item.reported_status, pending_reasons: Array(reasons), depends_on_positions: prerequisites(item), _untrusted_content_fields: ["summary"])
      end
      {
        batch_id: batch.id, kind: batch.kind, status: batch.status, approval_url: context.approval_url(batch),
        risk_level: batch.risk_level, risk_reasons: batch.risk_reasons,
        rejection_reason: batch.rejection_reason, decided_at: batch.decided_at,
        _untrusted_content_fields: (["rejection_reason"] if batch.rejection_reason.present?) || [],
        pending_reasons: items.flat_map { |item| item.fetch(:pending_reasons) }.uniq,
        items:,
      }
    end

    def can_review?(batch, user, all: true, user_session: nil)
      return false if user.locked? || !batch.reviewer_allowed?(user)

      matches = batch.items.map do |item|
        review_target!(batch, item, user, user_session:)
        true
      rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ArgumentError, KeyError
        false
      end
      matches.any? && (all ? matches.all? : matches.any?)
    end

    def review_target!(batch, item, user, user_session: nil)
      if batch.server_improvement?
        raise Authz::Forbidden unless user.admin? && user_session&.user_id == user.id && !user_session.impersonated?

        return nil
      elsif batch.sensitive_data?
        raise Authz::Forbidden unless batch.reviewer_allowed?(user)

        target = Records.find!(item.parameters.fetch("record_type"), item.target_id)
        context = Context.new(connection: batch.connection, user:)
        if item.target_type != target.class.name || !Records.readable?(target, context:) ||
           !item.parameters.fetch("fields").all? { |field| SensitiveFields.visible?(target, field, context:) }
          raise Authz::Forbidden
        end

      else
        parameters = requested_parameters(item)
        references = item.parameters.fetch("step_references", {})
        context = Context.new(connection: batch.connection)
        if references.any? && (!user.admin? || context.connection.scoped_records.present?)
          raise Authz::Forbidden
        end

        target, destination = preview_targets(batch, item.action_name, item.target_type, item.target_id, references)
        ActionRegistry.enforce_scope!(context, item.action_name, target, parameters)
        raise Authz::Forbidden if item.action_name == "update_transfer_limit" && (!user_session || user_session.user_id != user.id)

        ActionRegistry.authorize!(item.action_name, target, parameters, user:, destination:, user_session:)
      end
      target
    end

    def approve!(batch, user:, user_session: nil)
      decide!(batch) do
        raise Authz::Forbidden unless can_review?(batch, user, all: false, user_session:)

        if batch.server_improvement?
          approve_improvement!(batch, user)
        elsif batch.sensitive_data?
          item = batch.items.sole
          review_target!(batch, item, user, user_session:)
          item.update!(status: :succeeded, executed_at: Time.current)
          batch.update!(status: :approved, approved_by_user: user, decided_at: Time.current)
          AuditLog.create!(
            connection: batch.connection, user: batch.requested_by_user, approved_by_user: user,
            approval_item: item, action_name: "approve_sensitive_data_access", needed_approval: true,
            target_type: item.target_type, target_id: item.target_id, agent_reason: batch.agent_reason,
            metadata: { fields: item.parameters.fetch("fields") }
          )
        else
          level, reasons = review_risk(batch, user)
          batch.update!(risk_level: level, risk_reasons: reasons)
          execute_items!(batch, actor: user, approved_by: user, user_session:)
        end
      end
    end

    def approve_improvement!(batch, user)
      item = batch.items.sole
      item.update!(status: :succeeded, result: { outcome: "reviewed_not_applied" }, executed_at: Time.current)
      batch.update!(status: :approved, approved_by_user: user, decided_at: Time.current)
      AuditLog.create!(
        connection: batch.connection, user: batch.requested_by_user, approved_by_user: user,
        approval_item: item, action_name: "review_server_improvement", needed_approval: true,
        target_type: batch.class.name, target_id: batch.id, before_state: { status: "pending" },
        after_state: { status: "approved", outcome: "reviewed_not_applied" },
        metadata: { evidence_log_ids: item.parameters.fetch("evidence_log_ids") }
      )
    end

    def reject!(batch, user:, reason:, user_session: nil)
      decide!(batch) do
        raise Authz::Forbidden unless can_review?(batch, user, user_session:)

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

    def execute_items!(batch, actor:, approved_by: nil, user_session: nil)
      statuses = {}
      batch.items.order(:position).each do |item|
        if prerequisites(item).any? { |position| statuses[position] != "succeeded" }
          item.update!(status: :skipped_dependency, error_message: "The prerequisite action did not succeed")
        else
          execute_item!(batch, item, actor:, approved_by:, user_session:)
        end
        statuses[item.position] = item.status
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

    def execute_item!(batch, item, actor:, approved_by:, user_session:)
      ApprovalItem.transaction(requires_new: true) do
        parameters = requested_parameters(item)
        references = item.parameters.fetch("step_references", {})
        resolved = references.transform_values do |step, field|
          result = batch.items.find_by!(position: step, status: "succeeded").result
          raise ArgumentError, "Prerequisite did not create an organization" unless result["target_type"] == "Event" && result["outcome"] == "executed"

          result.fetch(field)
        end
        target = ActionRegistry.resolve_target(item.action_name, item.target_type, resolved.delete("target_id") || item.target_id)
        facts = item.parameters.fetch("reviewed_facts").dup
        if (destination_id = resolved["destination_event_id"] || resolved["event_id"])
          facts["recipient_id"] = destination_id
        end
        facts["record"] = "Event ##{target.id}" if references.key?("target_id") && facts["record"] == "Event #"
        result = ActionRegistry.execute_action!(
          action_name: item.action_name, target:, parameters: parameters.merge(resolved), reviewed_facts: facts,
          user_session:,
          acting_user: actor, connection: batch.connection, approved_by:, approval_item: item, agent_reason: batch.agent_reason
        )
        item.update!(status: result[:outcome] == "deferred_external_provider" ? :deferred : :succeeded, result:, executed_at: Time.current)
      end
    rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, AASM::InvalidTransition, Governance::Error, ArgumentError, KeyError => error
      message = case error
                when Authz::NotAuthorized then "Authorization no longer permits this action"
                when ActiveRecord::RecordNotFound then "A required record is no longer available"
                when ArgumentError, Governance::Error then error.message
                else "The action's preconditions were not met"
                end
      item.update!(status: :failed, error_message: message, executed_at: Time.current)
    rescue => error
      Rails.error.report(error, handled: true)
      item.update!(status: :failed, error_message: "HCB could not complete this action", executed_at: Time.current)
    end

  end
end
