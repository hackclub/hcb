# frozen_string_literal: true

module AdminMcp
  class ApprovalsController < ApplicationController
    layout "admin_mcp"
    before_action :load_batch

    def show
      items = @batch.items.order(:position).to_a
      @items = items.filter_map do |item|
        target = ActionBatch.review_target!(@batch, item, current_user, user_session: current_session)
        requested = ActionBatch.requested_parameters(item)
        references = item.parameters.fetch("step_references", {})
        current_summary = if @batch.action? && references.empty?
                            ActionRegistry.summarize_item(action_name: item.action_name, target:, parameters: requested)
                          end
        funding_step = ActionBatch.funding_step(items, item)&.position&.next if item.action_name == "create_organization" && requested["unfreeze"]
        { item:, live: live_state(target), requested:, current_summary:, funding_step:, organizations: live_organizations(item, target, requested, references) }
      rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ArgumentError, KeyError
        nil
      end
      raise Authz::Forbidden if @items.empty?

      @can_reject = @items.length == @batch.items.size
      @risk_level, @risk_reasons = ActionBatch.review_risk(@batch, current_user)
      @risk_color = { "routine" => "info", "elevated" => "warning", "high" => "error" }.fetch(@risk_level)
    end

    def approve
      raise Authz::Forbidden unless ActionBatch.can_review?(@batch, current_user, all: false, user_session: current_session)

      allowed = %w[authenticity_token high_risk_confirmation]
      return head :unprocessable_content if (request.request_parameters.keys - allowed).any? || request.query_parameters.any?
      return head :unprocessable_content if ActionBatch.review_risk(@batch, current_user).first == "high" && params[:high_risk_confirmation] != "1"

      if @batch.pending? && @batch.items.where(action_name: ActionRegistry::SUDO_ACTIONS).exists? && !enforce_sudo_mode
        return
      end

      ActionBatch.approve!(@batch, user: current_user, user_session: current_session)
      redirect_to admin_mcp_approval_path(@batch), status: :see_other
    rescue ArgumentError => error
      redirect_to admin_mcp_approval_path(@batch), alert: error.message, status: :see_other
    end

    def reject
      ActionBatch.reject!(@batch, user: current_user, user_session: current_session, reason: params.permit(:rejection_reason)[:rejection_reason].presence)
      redirect_to admin_mcp_approval_path(@batch), status: :see_other
    rescue ArgumentError => error
      redirect_to admin_mcp_approval_path(@batch), alert: error.message, status: :see_other
    end

    private

    def load_batch
      authorize! current_user, to: :show?
      raise Authz::Forbidden if current_session.impersonated? || current_user.locked?

      @batch = ApprovalBatch.find(params[:id])
      response.headers["Cache-Control"] = "no-store"
    end

    def live_state(target)
      return unless target&.persisted?

      context = Context.new(connection: @batch.connection, user: current_user)
      return unless live_state_visible?(target, context)

      target = target.commentable if target.is_a?(Comment)
      return unless live_state_visible?(target, context)

      case target
      when OrganizerPosition
        {
          record_type: "organizer_position", id: target.id, url: event_team_path(target.event), name: target.user.name,
          status: target.deleted? ? "removed" : target.role,
        }
      when GSuite
        { record_type: "workspace", id: target.id, url: g_suite_path(target), name: target.domain, status: target.aasm_state }
      when CheckDeposit
        {
          record_type: "check_deposit", id: target.id, url: admin_check_deposit_path(target.id), status: target.increase_status,
          amount_cents: target.amount_cents,
        }
      when Ledger::Item
        {
          record_type: "ledger_item", id: target.id, url: ledger_item_path(target),
          comments: RecordSerializer.comments(target, context:),
          tags: RecordSerializer.tags(target, context:),
        }
      when HcbCode
        live_state(target.ledger_item) if target.ledger_item
      else
        if Records::TYPES.values.any? { |model, *| target.is_a?(model) }
          detail = RecordSerializer.serialize_detail(target, context:)
          detail[:tags] = RecordSerializer.tags(target, context:) unless detail.key?(:tags)
          detail
        end
      end
    end

    def live_state_visible?(target, context)
      case target
      when Contract then Records.readable?(target, context:)
      when OrganizerPosition then Records.readable?(target.event, context:)
      when IncreaseCheck then context.authz.allowed_to?(:view_processing_tools?, target)
      when PaypalTransfer then context.staff_read? && Records.readable?(target.event, context:)
      else context.authz.allowed_to?(:show?, target)
      end
    end

    def live_organizations(item, target, requested, references)
      events = case item.action_name
               when "create_disbursement"
                 destination = Event.find(requested["destination_event_id"] || requested["event_id"]) unless references.key?("destination_event_id") || references.key?("event_id")
                 { "Source organization" => target, "Destination organization" => destination }
               when "approve_disbursement"
                 { "Source organization" => target.source_event, "Destination organization" => target.event }
               when "approve_ach_transfer", "reject_ach_transfer", "send_wire", "reject_wire", "approve_workspace",
                    "submit_check_deposit", "reject_check_deposit", "remove_user_from_organization"
                 { "Source organization" => target.event }
               else {}
               end
      context = Context.new(connection: @batch.connection, user: current_user, base_url: request.base_url)
      events.filter_map do |label, event|
        next unless event&.persisted? && Records.readable?(event, context:)

        [label, RecordSerializer.serialize_summary(event, context:)]
      end
    end

  end
end
