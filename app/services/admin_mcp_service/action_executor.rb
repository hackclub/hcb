# frozen_string_literal: true

module AdminMcpService
  # Previews, drift-checks, executes, and undoes AdminMcp::Request steps.
  #
  # Satisfies:
  # - A3: Anyone who could take/approve the action in HCB today can approve it.
  # - A4: Exact targets, amounts, and recipients shown before execution.
  # - A6: Live drift check comparing proposal snapshot vs current DB state + agent-modified flags.
  # - A7/A8: Independent batches and dependent plans ($step_id.db_id / $step_id.id / $step_id.slug).
  # - A10: Re-checks authorization & state at execution time; dependent steps skip on failure,
  #        independent steps still run, completed steps stand.
  # - A16: 1-click Undo for completed internal & reversible actions.
  class ActionExecutor
    STEP_REF_REGEX = /\A\$([a-zA-Z0-9_-]+)\.([a-zA-Z0-9_]+)\z/

    # Builds a rich preview + before_snapshot for one action step when proposed.
    def preview_step(step_id:, action_name:, params:, context:, depends_on: nil, atomic_group: nil)
      action_def = ActionRegistry.find!(action_name)
      validate_required_params!(action_def, params)

      before_snapshot = capture_snapshot(action_name, params, context)
      live_summary = summarize_target(action_name, params, before_snapshot, context)
      agent_indicators = collect_agent_indicators(action_name, params, context)

      {
        "step_id"                   => step_id,
        "action"                    => action_name,
        "category"                  => action_def.category,
        "internal_and_reversible"   => action_def.internal_and_reversible?,
        "undoable"                  => action_def.undoable,
        "params"                    => params,
        "depends_on"                => depends_on,
        "atomic_group"              => atomic_group,
        "before_snapshot"           => before_snapshot,
        "live_target_summary"       => live_summary,
        "agent_modified_indicators" => agent_indicators,
        "status"                    => "pending",
        "result"                    => nil,
        "error"                     => nil,
        "undo_payload"              => nil,
        "undone_at"                 => nil
      }
    end

    # A6: Compare each step's proposal-time snapshot against LIVE DB state for the approval UI.
    def live_drift_report(request, viewer:)
      ctx = Context.new(user: viewer, token: request.connection.api_token, connection: request.connection)
      request.steps.map do |step|
        current_snapshot = capture_snapshot(step["action"], step["params"] || {}, ctx)
        original = step["before_snapshot"] || {}
        diffs = {}

        (original.keys | current_snapshot.keys).each do |k|
          next if original[k] == current_snapshot[k]

          diffs[k] = { at_proposal: original[k], now: current_snapshot[k] }
        end

        {
          step_id: step["step_id"],
          action: step["action"],
          drifted: diffs.any?,
          diffs:,
          current_snapshot:,
          indicators: collect_agent_indicators(step["action"], step["params"], ctx).reject { |entry| entry[:request_uid] == request.request_uid },
          changed_target: material_change?(step["action"], diffs.keys),
          approver_authorized: can_actor_execute_step?(step, actor: viewer, connection: request.connection)
        }
      end
    end

    # A3/A10: Checks if a signed-in human approver can execute/approve a request.
    def approver_can_approve_request?(request, approver:)
      return false unless approver.present? && !approver.locked?
      return false if approver.pretend_is_not_admin? && request.steps.any? { |s| staff_required_action?(s["action"]) }

      return false if request.requester_id != approver.id && request.steps.any? { |s| s["action"] == "reveal_sensitive" }

      request.steps.all? { |s| can_actor_execute_step?(s, actor: approver, connection: request.connection, allow_unresolved_refs: true) }
    end

    # Executes an approved or auto-allowed AdminMcp::Request.
    def execute_request!(request, approver:, auto_executed: false, decision_note: nil)
      # Atomic compare-and-swap prevents double execution on concurrent approval clicks!
      request.with_lock do
        unless auto_executed == request.auto_executed? && (auto_executed || approver_can_approve_request?(request, approver:))
          raise Errors::NotAuthorized, "This request cannot be approved by this reviewer."
        end
        unless request.pending?
          raise Errors::InvalidPlan, "Request #{request.request_uid} is already '#{request.status}' and cannot be executed again."
        end
        if !auto_executed && request.expired?
          raise Errors::InvalidPlan, "Request #{request.request_uid} has expired."
        end
        if !auto_executed && !request.connection.active?
          raise Errors::InvalidPlan, "Agent connection was disconnected."
        end

        attrs = {
          status: "executing",
          approver: auto_executed ? nil : approver,
          approved_at: auto_executed ? nil : Time.current
        }
        attrs[:decision_note] = decision_note if decision_note.present?
        request.update!(attrs)
      end

      step_outputs = {}
      updated_steps = request.steps.deep_dup
      succeeded = 0
      failed = 0
      skipped = 0

      # Partition consecutive steps sharing an atomic_group (Open Question #4)
      i = 0
      while i < updated_steps.size
        step = updated_steps[i]
        group = step["atomic_group"]

        if group.present?
          group_indices = []
          while i < updated_steps.size && updated_steps[i]["atomic_group"] == group
            group_indices << i
            i += 1
          end

          execute_atomic_group!(group_indices, updated_steps, step_outputs, request:, approver:, auto_executed:)
        else
          execute_single_step!(step, step_outputs, request:, approver:, auto_executed:)
          i += 1
        end
      end

      updated_steps.each do |s|
        case s["status"]
        when "completed" then succeeded += 1
        when "failed" then failed += 1
        when "skipped_dependency_failed" then skipped += 1
        end
      end

      final_status = if failed.zero? && skipped.zero?
                       "completed"
                     elsif succeeded.positive?
                       "partially_failed"
                     else
                       "failed"
                     end

      request.update!(
        steps: updated_steps,
        status: final_status,
        executed_at: Time.current
      )

      request
    end

    # A16: 1-click Undo for completed internal & reversible actions.
    def undo_request!(request, actor:)
      raise Errors::InvalidPlan, "Request cannot be undone." unless request.undoable?

      request.with_lock do
        raise Errors::InvalidPlan, "Request cannot be undone." unless request.undoable?
        raise Errors::NotAuthorized, "Only the requester can undo this change." unless request.requester_id == actor.id

        undo_steps!(request, actor:)
      end
    end

    def undo_steps!(request, actor:)
      updated_steps = request.steps.deep_dup
      undone_any = false

      updated_steps.reverse_each do |step|
        next unless step["status"] == "completed" && step["undo_payload"].present? && step["undone_at"].blank?

        unless can_actor_execute_step?(step, actor:, connection: request.connection)
          raise Errors::NotAuthorized, "You no longer have permission for this change."
        end

        undo_step!(step, actor:)
        step["undone_at"] = Time.current.iso8601
        step["undone_by_id"] = actor.id
        undone_any = true
      end

      if undone_any
        request.update!(steps: updated_steps, status: "undone")
      end

      request
    end

    private :undo_steps!

    private

    def material_change?(action, keys)
      fields = case action
               when "approve_disbursement", "reject_disbursement" then %w[amount_cents source_event_id destination_event_id aasm_state]
               when "approve_ach_transfer" then %w[amount_cents event_id recipient_name aasm_state updated_at]
               when "create_disbursement" then %w[source_event_id destination_event_id]
               when "add_transaction_tag", "remove_transaction_tag" then %w[tag_label amount_cents]
               else %w[event_id target_id record_id]
               end
      keys.intersect?(fields)
    end

    def execute_atomic_group!(indices, updated_steps, step_outputs, request:, approver:, auto_executed:)
      ActiveRecord::Base.transaction(requires_new: true) do
        indices.each do |idx|
          step = updated_steps[idx]
          execute_single_step!(step, step_outputs, request:, approver:, auto_executed:, reraise_on_error: true)
          raise Errors::InvalidPlan, "A required step was skipped." unless step["status"] == "completed"
        end
      end
    rescue => e
      indices.each do |idx|
        step = updated_steps[idx]
        step["status"] = "failed"
        step["error"] ||= "Atomic group '#{step['atomic_group']}' rolled back: #{e.message}"
        step["result"] = nil
        step["undo_payload"] = nil
        step_outputs[step["step_id"]] = { status: "failed" }
      end
    end

    def execute_single_step!(step, step_outputs, request:, approver:, auto_executed:, reraise_on_error: false)
      dep = step["depends_on"]
      if dep.present?
        dep_step_output = step_outputs[dep.to_s]
        if dep_step_output.nil? || dep_step_output[:status] != "completed"
          step["status"] = "skipped_dependency_failed"
          step["error"] = "Skipped because dependency step '#{dep}' did not complete."
          step_outputs[step["step_id"].to_s] = { status: "skipped_dependency_failed" }
          return
        end
      end

      resolved_params = substitute_step_refs(step["params"] || {}, step_outputs)

      outcome = ActiveRecord::Base.transaction(requires_new: true) do
        connection = request.connection.reload
        mode = connection.effective_policy_for(step["action"])
        requesting_user = Context.new(user: request.requester.reload, token: connection.api_token, connection:).effective_user
        resolved = step.merge("params" => resolved_params)
        if !connection.active? || requesting_user.locked? || mode == "block" || (auto_executed && mode != "allow")
          raise Errors::NotAuthorized, "The assistant no longer has permission. Submit a new request."
        end

        verify_target!(step, resolved_params)
        unless [approver, requesting_user].all? { |user| can_actor_execute_step?(resolved, actor: user, connection:) }
          raise Errors::NotAuthorized, "Permissions changed. Submit a new request."
        end

        perform_action!(action_name: step["action"], params: resolved_params, actor: approver, request:, auto_executed:)
      end

      step["affected_record"] = affected_record(step["action"], resolved_params, outcome[:result])
      step["status"] = "completed"
      step["result"] = outcome[:result]
      step["undo_payload"] = outcome[:undo_payload]
      step["executed_at"] = Time.current.iso8601
      step_outputs[step["step_id"].to_s] = { status: "completed", data: outcome[:result] }
    rescue => e
      step["status"] = "failed"
      step["error"] = e.message
      step_outputs[step["step_id"].to_s] = { status: "failed", error: e.message }
      raise if reraise_on_error
    end

    # Compare immutable proposal facts inside the transaction that performs the change.
    # A stale step fails independently, so its dependents skip and unrelated work continues.
    def verify_target!(step, params)
      before = step.fetch("before_snapshot")
      unchanged = case step["action"]
                  when "approve_disbursement", "reject_disbursement"
                    transfer = Disbursement.lock.find(before.fetch("disbursement_id"))
                    params["id"] = transfer.id
                    transfer.amount == before["amount_cents"] && transfer.aasm_state == before["aasm_state"] &&
                    transfer.source_event_id == before["source_event_id"] && transfer.event_id == before["destination_event_id"]
                  when "approve_ach_transfer"
                    transfer = AchTransfer.lock.find(before.fetch("ach_transfer_id"))
                    params["id"] = transfer.id
                    transfer.amount == before["amount_cents"] && transfer.aasm_state == before["aasm_state"] &&
                    transfer.event_id == before["event_id"] && transfer.recipient_name == before["recipient_name"] &&
                    transfer.updated_at.iso8601(6) == before["updated_at"]
                  when "create_disbursement"
                    %w[source_event_id destination_event_id].all? do |field|
                      next true if step["params"][field].to_s.match?(STEP_REF_REGEX)

                      event = ResourceRegistry.resolve_record(Event, params[field])
                      params[field] = event&.id
                      event && event.id == before[field]
                    end
                  when "add_event_tag", "remove_event_tag", "toggle_event_freeze"
                    return if step["params"]["event_id"].to_s.match?(STEP_REF_REGEX)

                    event = ResourceRegistry.resolve_record(Event, params["event_id"])
                    params["event_id"] = event&.id
                    event && event.id == before["event_id"]
                  when "add_transaction_tag", "remove_transaction_tag"
                    tag = Tag.lock.find(params["tag_id"])
                    item = Ledger::Item.lock.find(params["ledger_item_id"])
                    tag.label == before["tag_label"] && item.amount_cents == before["amount_cents"]
                  when "reveal_sensitive", "add_comment"
                    record = ResourceRegistry.find!(params["resource"]).id_resolver.call(params["id"])
                    params["id"] = record&.id
                    record && record.id == (before["record_id"] || before["target_id"])
                  else
                    true
                  end
      raise Errors::InvalidPlan, "The target or transfer details changed. Submit a new request." unless unchanged
    end

    def substitute_step_refs(params, step_outputs)
      params.transform_values do |val|
        if val.is_a?(String) && (m = val.match(STEP_REF_REGEX))
          ref_step = m[1]
          ref_field = m[2]
          out = step_outputs.dig(ref_step, :data)
          raise Errors::InvalidPlan, "Missing output from dependency step '$#{ref_step}.#{ref_field}'" if out.nil?

          out[ref_field] || out[ref_field.to_sym] || raise(Errors::InvalidPlan, "Step '#{ref_step}' did not produce field '#{ref_field}'")
        else
          val
        end
      end
    end

    def can_actor_execute_step?(step, actor:, connection:, allow_unresolved_refs: false)
      action_name = step["action"].to_s
      params = step["params"] || {}
      action_def = ActionRegistry.find(action_name)
      return false unless action_def && !action_def.prohibited?

      authz = Authz.for(actor, api: nil, user_session: nil)

      case action_name
      when "add_event_tag", "remove_event_tag"
        return false unless actor.admin?

        ev = resolve_or_allow_ref(Event, params["event_id"], allow_unresolved_refs)
        return true if ev == :deferred_ref

        ev.present? && connection.allows_record_scope?(ev)
      when "add_transaction_tag", "remove_transaction_tag"
        li = Ledger::Item.find_by(id: params["ledger_item_id"])
        tag = Tag.find_by(id: params["tag_id"])
        return false unless li && tag && tag.event_id == li.primary_ledger&.event_id

        event = tag.event
        connection.allows_record_scope?(event) && authz.allowed_to?(:toggle_tag?, li)
      when "reveal_sensitive"
        res_def = ResourceRegistry.find(params["resource"])
        return false unless res_def

        rec = res_def.id_resolver.call(params["id"])
        return false unless rec && actor.id == connection.user_id && connection.allows_record_scope?(rec)

        ctx = Context.new(user: actor, token: connection.api_token, connection:)
        return false unless ResourceRegistry.authorized_relation(res_def, ctx).exists?(id: rec.id)
        return false if res_def.policy_class&.method_defined?(:show?) && !ctx.allowed_to?(:show?, rec, with: res_def.policy_class)

        Array(params["fields"]).all? do |f|
          next false unless (rec.class.column_names + Array(res_def.policy_class&.field_rules&.keys).map(&:to_s) + FieldClassifier.encrypted_attribute_names(rec.class)).include?(f.to_s)

          cls = FieldClassifier.classify(rec.class, f, policy_class: res_def.policy_class)
          cls == :sensitive && FieldClassifier.viewer_may_see_sensitive?(context: ctx, record: rec, field_name: f, policy_class: res_def.policy_class)
        end
      when "create_organization"
        authz.allowed_to?(:create?, Event.new) && !connection.record_scoped?
      when "create_disbursement"
        src = resolve_or_allow_ref(Event, params["source_event_id"], allow_unresolved_refs)
        dst = resolve_or_allow_ref(Event, params["destination_event_id"], allow_unresolved_refs)
        return false unless src && dst
        return false unless [src, dst].all? { |event| event == :deferred_ref ? !connection.record_scoped? : connection.allows_record_scope?(event) }
        return actor.admin? if src == :deferred_ref || dst == :deferred_ref

        authz.allowed_to?(:create?, Disbursement.new(source_event: src, destination_event: dst))
      when "approve_disbursement", "reject_disbursement"
        disb = ResourceRegistry.resolve_record(Disbursement, params["id"])
        return false unless disb && connection.allows_record_scope?(disb)

        authz.allowed_to?(action_name == "approve_disbursement" ? :approve? : :reject?, disb)
      when "approve_ach_transfer"
        ach = ResourceRegistry.resolve_record(AchTransfer, params["id"])
        return false unless ach && connection.allows_record_scope?(ach)

        authz.allowed_to?(:approve?, ach)
      when "toggle_event_freeze"
        ev = resolve_or_allow_ref(Event, params["event_id"], allow_unresolved_refs)
        return actor.admin? if ev == :deferred_ref

        ev.present? && connection.allows_record_scope?(ev) && actor.admin?
      when "add_comment"
        res_def = ResourceRegistry.find(params["resource"])
        return false unless res_def

        rec = res_def.id_resolver.call(params["id"])
        return false unless rec && rec.class.included_modules.include?(Commentable) && connection.allows_record_scope?(rec)

        authz.allowed_to?(:create?, Comment.new(commentable: rec, user: actor, admin_only: params["admin_only"]))
      else
        false
      end
    end

    def perform_action!(action_name:, params:, actor:, request:, auto_executed:)
      case action_name
      when "add_event_tag"
        event = ResourceRegistry.resolve_record(Event, params["event_id"]) || raise(Errors::InvalidPlan, "Organization not found")
        tag = EventTag.find_by(name: params["tag_name"])
        created_tag = tag.nil?
        tag ||= EventTag.create!(name: params["tag_name"], purpose: params["purpose"])
        already_attached = event.event_tags.exists?(tag.id)
        event.event_tags << tag unless already_attached

        {
          result: { event_id: event.id, event_slug: event.slug, tag_id: tag.id, tag_name: tag.name, already_attached: },
          undo_payload: already_attached ? nil : { "op" => "remove_event_tag", "event_id" => event.id, "tag_id" => tag.id, "created_tag" => created_tag }
        }
      when "remove_event_tag"
        event = ResourceRegistry.resolve_record(Event, params["event_id"]) || raise(Errors::InvalidPlan, "Organization not found")
        tag = EventTag.find_by(name: params["tag_name"]) || raise(Errors::InvalidPlan, "EventTag '#{params['tag_name']}' not found")
        was_attached = event.event_tags.exists?(tag.id)
        event.event_tags.delete(tag) if was_attached

        {
          result: { event_id: event.id, event_slug: event.slug, tag_id: tag.id, tag_name: tag.name, removed: was_attached },
          undo_payload: was_attached ? { "op" => "add_event_tag", "event_id" => event.id, "tag_id" => tag.id } : nil
        }
      when "add_transaction_tag"
        li = Ledger::Item.find(params["ledger_item_id"])
        tag = Tag.find(params["tag_id"])
        existing = Ledger::Item::Tag.find_by(ledger_item: li, tag:)
        Ledger::Item::Tag.create!(ledger_item: li, tag:) unless existing

        {
          result: { ledger_item_id: li.id, tag_id: tag.id, tag_label: tag.label, already_attached: existing.present? },
          undo_payload: existing.present? ? nil : { "op" => "remove_transaction_tag", "ledger_item_id" => li.id, "tag_id" => tag.id }
        }
      when "remove_transaction_tag"
        lit = Ledger::Item::Tag.find_by(ledger_item_id: params["ledger_item_id"], tag_id: params["tag_id"])
        raise Errors::InvalidPlan, "Tag is not attached to this ledger item" unless lit

        undo = { "op" => "add_transaction_tag", "ledger_item_id" => lit.ledger_item_id, "tag_id" => lit.tag_id }
        lit.destroy!
        {
          result: { ledger_item_id: params["ledger_item_id"].to_i, tag_id: params["tag_id"].to_i, removed: true },
          undo_payload: undo
        }
      when "reveal_sensitive"
        res_def = ResourceRegistry.find!(params["resource"])
        record = res_def.id_resolver.call(params["id"]) || raise(Errors::InvalidPlan, "Record not found")
        fields = Array(params["fields"]).map(&:to_s).uniq
        grant = AdminMcp::SensitiveGrant.create!(
          request:,
          connection: request.connection,
          approver: actor,
          record_type: record.class.name,
          record_id: record.id,
          fields:,
          expires_at: AdminMcp::SensitiveGrant::DEFAULT_DURATION.from_now
        )

        {
          result: {
            grant_id: grant.id,
            resource: res_def.name,
            record_id: record.id,
            expires_at: grant.expires_at.iso8601
          },
          undo_payload: nil
        }
      when "create_organization"
        event = Event.create!(
          name: params["name"],
          slug: params["slug"].presence || params["name"].to_s.parameterize,
          description: params["description"],
          demo_mode: ActiveModel::Type::Boolean.new.cast(params["demo_mode"]) || false,
          is_public: ActiveModel::Type::Boolean.new.cast(params["is_public"]) || false
        )
        {
          result: {
            id: event.try(:public_id) || event.id.to_s,
            db_id: event.id,
            slug: event.slug,
            name: event.name
          },
          undo_payload: nil
        }
      when "create_disbursement"
        src = ResourceRegistry.resolve_record(Event, params["source_event_id"]) || raise(Errors::InvalidPlan, "Source organization not found")
        dst = ResourceRegistry.resolve_record(Event, params["destination_event_id"]) || raise(Errors::InvalidPlan, "Destination organization not found")
        amount = params["amount_cents"].to_i
        raise Errors::InvalidPlan, "amount_cents must be positive" unless amount.positive?

        disb = Disbursement.create!(
          source_event: src,
          destination_event: dst,
          source_ledger: src.ledger,
          destination_ledger: dst.ledger,
          amount:,
          name: params["name"],
          transfer_type: "transfer",
          requested_by: actor,
          should_charge_fee: ActiveModel::Type::Boolean.new.cast(params["should_charge_fee"]) || false
        )
        {
          result: {
            id: disb.try(:public_id) || disb.id.to_s,
            db_id: disb.id,
            amount_cents: disb.amount,
            aasm_state: disb.aasm_state,
            source_event_slug: src.slug,
            destination_event_slug: dst.slug
          },
          undo_payload: nil
        }
      when "approve_disbursement"
        disb = ResourceRegistry.resolve_record(Disbursement, params["id"]) || raise(Errors::InvalidPlan, "Disbursement not found")
        raise Errors::InvalidPlan, "Disbursement is in state '#{disb.aasm_state}' and cannot be approved" unless disb.may_mark_approved?

        # Enforce HCB's real governance transfer limit if configured for this admin
        if Governance::Admin::Transfer::Limit.exists?(user: actor)
          GovernanceService::Admin::Transfer::Approval.new(
            transfer: disb,
            amount_cents: disb.amount.to_i,
            user: actor
          ).ensure_may_approve!
        end

        disb.mark_approved!(actor)
        {
          result: { id: disb.try(:public_id) || disb.id.to_s, db_id: disb.id, aasm_state: disb.aasm_state, fulfilled_by_id: actor.id },
          undo_payload: nil
        }
      when "reject_disbursement"
        disb = ResourceRegistry.resolve_record(Disbursement, params["id"]) || raise(Errors::InvalidPlan, "Disbursement not found")
        raise Errors::InvalidPlan, "Disbursement is in state '#{disb.aasm_state}' and cannot be rejected" unless disb.may_mark_rejected?

        disb.mark_rejected!(actor)
        {
          result: { id: disb.try(:public_id) || disb.id.to_s, db_id: disb.id, aasm_state: disb.aasm_state, rejected_by_id: actor.id },
          undo_payload: nil
        }
      when "approve_ach_transfer"
        ach = ResourceRegistry.resolve_record(AchTransfer, params["id"]) || raise(Errors::InvalidPlan, "ACH transfer not found")
        if Governance::Admin::Transfer::Limit.exists?(user: actor)
          GovernanceService::Admin::Transfer::Approval.new(
            transfer: ach,
            amount_cents: ach.amount.to_i,
            user: actor
          ).ensure_may_approve!
        end

        raise Errors::InvalidPlan, "ACH transfer cannot transition from '#{ach.aasm_state}'" unless ach.respond_to?(:may_mark_approved?) && ach.may_mark_approved?

        ach.mark_approved!
        {
          result: { id: ach.try(:public_id) || ach.id.to_s, db_id: ach.id, aasm_state: ach.aasm_state },
          undo_payload: nil
        }
      when "toggle_event_freeze"
        event = ResourceRegistry.resolve_record(Event, params["event_id"]) || raise(Errors::InvalidPlan, "Organization not found")
        should_freeze = ActiveModel::Type::Boolean.new.cast(params["freeze"])
        event.update!(financially_frozen: should_freeze)
        {
          result: { event_id: event.id, slug: event.slug, financially_frozen: event.try(:financially_frozen?) },
          undo_payload: nil
        }
      when "add_comment"
        res_def = ResourceRegistry.find!(params["resource"])
        record = res_def.id_resolver.call(params["id"]) || raise(Errors::InvalidPlan, "Record not found")
        comment = Comment.create!(
          commentable: record,
          user: actor,
          content: params["content"],
          admin_only: ActiveModel::Type::Boolean.new.cast(params["admin_only"]) || false
        )
        {
          result: { comment_id: comment.id, public_id: comment.try(:public_id), admin_only: comment.admin_only? },
          undo_payload: nil
        }
      else
        raise Errors::UnknownAction, "Unsupported action '#{action_name}'"
      end
    end

    def undo_step!(step, actor:)
      payload = step["undo_payload"] || {}
      case payload["op"]
      when "remove_event_tag"
        raise Errors::NotAuthorized, "Admin required to undo event tag" unless actor.admin?

        event = Event.find(payload["event_id"])
        tag = EventTag.lock.find(payload["tag_id"])
        event.event_tags.delete(tag)
        tag.destroy! if payload["created_tag"] && !tag.events.exists? && tag.name == step.dig("params", "tag_name") && tag.purpose == step.dig("params", "purpose")
      when "add_event_tag"
        raise Errors::NotAuthorized, "Admin required to undo event tag removal" unless actor.admin?

        event = Event.find(payload["event_id"])
        tag = EventTag.find(payload["tag_id"])
        event.event_tags << tag unless event.event_tags.exists?(tag.id)
      when "remove_transaction_tag"
        item_id, tag_id = payload["ledger_item_tag_id"] || payload.values_at("ledger_item_id", "tag_id")
        lit = Ledger::Item::Tag.find_by(ledger_item_id: item_id, tag_id:)
        lit&.destroy!
      when "add_transaction_tag"
        Ledger::Item::Tag.find_or_create_by!(ledger_item_id: payload["ledger_item_id"], tag_id: payload["tag_id"])
      else
        raise Errors::InvalidPlan, "Step '#{step['step_id']}' cannot be undone."
      end
    end

    def validate_required_params!(action_def, params)
      missing = action_def.required_params.select { |k| params[k].nil? || (params[k].respond_to?(:empty?) && params[k].empty?) }
      raise Errors::InvalidPlan, "Action '#{action_def.name}' is missing required params: #{missing.join(', ')}" if missing.any?
    end

    def resolve_or_allow_ref(klass, value, allow_ref)
      return :deferred_ref if allow_ref && value.is_a?(String) && value.match?(STEP_REF_REGEX)

      ResourceRegistry.resolve_record(klass, value)
    end

    def staff_required_action?(action_name)
      %w[add_event_tag remove_event_tag create_organization approve_disbursement reject_disbursement approve_ach_transfer toggle_event_freeze].include?(action_name.to_s)
    end

    def capture_snapshot(action_name, params, context)
      case action_name.to_s
      when "add_event_tag", "remove_event_tag", "toggle_event_freeze"
        ev = ResourceRegistry.resolve_record(Event, params["event_id"])
        return {} unless ev

        {
          "event_id"                => ev.id,
          "slug"                    => ev.slug,
          "name"                    => ev.name,
          "balance_cents"           => ev.try(:balance_v2_cents),
          "available_balance_cents" => ev.try(:balance_available_v2_cents),
          "financially_frozen"      => ev.try(:financially_frozen?),
          "event_tags"              => ev.event_tags.pluck(:name).sort,
          "hcb_url"                 => ResourceRegistry.build_hcb_url(ev, context.base_url)
        }
      when "approve_disbursement", "reject_disbursement"
        d = ResourceRegistry.resolve_record(Disbursement, params["id"])
        return {} unless d

        {
          "disbursement_id"                => d.id,
          "source_event_id"                => d.source_event_id,
          "destination_event_id"           => d.event_id,
          "aasm_state"                     => d.aasm_state,
          "amount_cents"                   => d.amount,
          "source_event_name"              => d.source_event&.name,
          "source_event"                   => d.source_event&.slug,
          "destination_event_name"         => d.destination_event&.name,
          "destination_event"              => d.destination_event&.slug,
          "source_balance_cents"           => d.source_event&.try(:balance_v2_cents),
          "source_available_balance_cents" => d.source_event&.try(:balance_available_v2_cents),
          "requester"                      => d.requested_by&.name,
          "hcb_url"                        => ResourceRegistry.build_hcb_url(d, context.base_url),
          "source_org_url"                 => d.source_event ? ResourceRegistry.build_hcb_url(d.source_event, context.base_url) : nil,
          "destination_org_url"            => d.destination_event ? ResourceRegistry.build_hcb_url(d.destination_event, context.base_url) : nil,
          "updated_at"                     => d.updated_at&.iso8601
        }.compact
      when "approve_ach_transfer"
        a = ResourceRegistry.resolve_record(AchTransfer, params["id"])
        return {} unless a

        {
          "ach_transfer_id"     => a.id,
          "event_id"            => a.event_id,
          "bank_name"           => a.bank_name,
          "aasm_state"          => a.aasm_state,
          "amount_cents"        => a.amount,
          "recipient_name"      => a.recipient_name,
          "event"               => a.event&.slug,
          "event_balance_cents" => a.event&.try(:balance_v2_cents),
          "hcb_url"             => ResourceRegistry.build_hcb_url(a, context.base_url),
          "updated_at"          => a.updated_at&.iso8601(6)
        }
      when "create_disbursement"
        src = ResourceRegistry.resolve_record(Event, params["source_event_id"])
        dst = ResourceRegistry.resolve_record(Event, params["destination_event_id"])
        {
          "source_event_id"        => src&.id,
          "destination_event_id"   => dst&.id,
          "source_event_name"      => src&.name,
          "source_event"           => src&.slug || params["source_event_id"].to_s,
          "source_balance_cents"   => src&.try(:balance_v2_cents),
          "destination_event_name" => dst&.name,
          "destination_event"      => dst&.slug || params["destination_event_id"].to_s,
          "amount_cents"           => params["amount_cents"].to_i,
          "source_org_url"         => src ? ResourceRegistry.build_hcb_url(src, context.base_url) : nil,
          "destination_org_url"    => dst ? ResourceRegistry.build_hcb_url(dst, context.base_url) : nil
        }.compact
      when "add_transaction_tag", "remove_transaction_tag"
        item = Ledger::Item.find(params["ledger_item_id"])
        tag = Tag.find(params["tag_id"])
        {
          "ledger_item_id" => item.id,
          "amount_cents"   => item.amount_cents,
          "tag_label"      => tag.label,
          "attached"       => Ledger::Item::Tag.exists?(ledger_item: item, tag: tag),
          "hcb_url"        => ResourceRegistry.build_hcb_url(item, context.base_url)
        }
      when "create_organization"
        slug = params["slug"].presence || params["name"].to_s.parameterize
        { "slug" => slug, "address_taken" => Event.exists?(slug:) }
      when "add_comment"
        res_def = ResourceRegistry.find(params["resource"])
        rec = res_def&.id_resolver&.call(params["id"])
        {
          "target_resource"        => params["resource"].to_s,
          "target_id"              => rec&.id || params["id"].to_s,
          "existing_comment_count" => rec.respond_to?(:comments) ? rec.comments.count : nil,
          "hcb_url"                => rec ? ResourceRegistry.build_hcb_url(rec, context.base_url) : nil
        }.compact
      when "reveal_sensitive"
        res_def = ResourceRegistry.find(params["resource"])
        rec = res_def&.id_resolver&.call(params["id"])
        {
          "resource"  => params["resource"],
          "record_id" => rec&.id || params["id"],
          "fields"    => Array(params["fields"]).map(&:to_s),
          "hcb_url"   => rec ? ResourceRegistry.build_hcb_url(rec, context.base_url) : nil
        }.compact
      else
        raise Errors::InvalidPlan, "No review details available for this action."
      end
    end

    def summarize_target(action_name, params, snapshot, context)
      case action_name.to_s
      when "approve_disbursement"
        amt = snapshot["amount_cents"].to_i
        "Approve $#{'%.2f' % (amt / 100.0)} transfer from #{snapshot['source_event']} → #{snapshot['destination_event']} (currently #{snapshot['aasm_state']})"
      when "reject_disbursement"
        amt = snapshot["amount_cents"].to_i
        "Reject $#{'%.2f' % (amt / 100.0)} transfer from #{snapshot['source_event']} → #{snapshot['destination_event']}"
      when "create_disbursement"
        amt = params["amount_cents"].to_i
        "Create $#{'%.2f' % (amt / 100.0)} transfer from #{snapshot['source_event']} → #{snapshot['destination_event']} (memo: #{params['name']})"
      when "create_organization"
        "Create new HCB organization '#{params['name']}'"
      when "approve_ach_transfer"
        amt = snapshot["amount_cents"].to_i
        "Approve $#{'%.2f' % (amt / 100.0)} ACH transfer to #{snapshot['recipient_name']} from #{snapshot['event']}"
      when "reveal_sensitive"
        "Reveal sensitive fields [#{Array(params['fields']).join(', ')}] on #{params['resource']} #{params['id']} for 15 minutes"
      when "add_event_tag"
        "Add internal tag '#{params['tag_name']}' to #{snapshot['slug'] || params['event_id']}"
      when "remove_event_tag"
        "Remove internal tag '#{params['tag_name']}' from #{snapshot['slug'] || params['event_id']}"
      when "toggle_event_freeze"
        "#{ActiveModel::Type::Boolean.new.cast(params['freeze']) ? 'Freeze' : 'Unfreeze'} organization #{snapshot['slug'] || params['event_id']}"
      when "add_comment"
        "Post #{ActiveModel::Type::Boolean.new.cast(params['admin_only']) ? 'admin-only' : 'shared'} comment on #{params['resource']} #{params['id']}"
      else
        "#{action_name.to_s.humanize} (#{params.keys.join(', ')})"
      end
    end

    def affected_record(action, params, result)
      model, id = case action
                  when "add_comment" then [ResourceRegistry.find!(params["resource"]).model_class.base_class.name, params["id"]]
                  when "add_event_tag", "remove_event_tag", "toggle_event_freeze" then ["Event", result[:event_id]]
                  when "add_transaction_tag", "remove_transaction_tag" then ["Ledger::Item", params["ledger_item_id"]]
                  when "create_organization" then ["Event", result[:db_id]]
                  when "create_disbursement", "approve_disbursement", "reject_disbursement" then ["Disbursement", result[:db_id]]
                  when "approve_ach_transfer" then ["AchTransfer", result[:db_id]]
                  else return
                  end
      "#{model}:#{id}"
    end

    def collect_agent_indicators(action_name, params, context)
      target = case action_name.to_s
               when "approve_disbursement", "reject_disbursement"
                 ResourceRegistry.resolve_record(Disbursement, params["id"])
               when "add_event_tag", "remove_event_tag", "toggle_event_freeze"
                 ResourceRegistry.resolve_record(Event, params["event_id"])
               when "add_comment", "reveal_sensitive"
                 ResourceRegistry.find!(params["resource"]).id_resolver.call(params["id"])
               when "add_transaction_tag", "remove_transaction_tag"
                 Ledger::Item.find_by(id: params["ledger_item_id"])
               when "approve_ach_transfer"
                 ResourceRegistry.resolve_record(AchTransfer, params["id"])
               end
      return [] unless target

      res_def = ResourceRegistry.find(ResourceRegistry.resource_name_for_model(target.class))
      return [] unless res_def

      Serializer.new(context:, resource_def: res_def).send(:agent_modified_indicators, target)
    rescue
      []
    end

  end
end
