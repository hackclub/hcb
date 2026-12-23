# frozen_string_literal: true

module AdminMcp
  class ApprovalsController < ApplicationController
    layout "admin_mcp"
    before_action :load_batch

    def show
      @items = @batch.items.order(:position).filter_map do |item|
        target = ActionBatch.review_target!(@batch, item, current_user)
        requested = item.parameters.except("reviewed_facts")
        current_summary = if @batch.action?
                            ActionRegistry.summarize_item(action_name: item.action_name, target:, parameters: requested)
                          end
        { item:, live: live_state(target), requested:, current_summary: }
      rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ArgumentError, KeyError
        nil
      end
      raise Authz::Forbidden if @items.empty?

      @can_reject = @items.length == @batch.items.size
    end

    def approve
      raise Authz::Forbidden unless ActionBatch.can_review?(@batch, current_user, all: false)

      if @batch.pending? && @batch.items.where(action_name: ActionRegistry::SUDO_ACTIONS).exists? && !enforce_sudo_mode
        return
      end

      ActionBatch.approve!(@batch, user: current_user)
      redirect_to admin_mcp_approval_path(@batch), status: :see_other
    rescue ArgumentError => error
      redirect_to admin_mcp_approval_path(@batch), alert: error.message, status: :see_other
    end

    def reject
      ActionBatch.reject!(@batch, user: current_user, reason: params.permit(:rejection_reason)[:rejection_reason].presence)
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
      return unless target

      context = Context.new(connection: @batch.connection, user: current_user)
      return unless context.authz.allowed_to?(:show?, target)

      target = target.commentable if target.is_a?(Comment)
      return unless context.authz.allowed_to?(:show?, target)

      if target.is_a?(Ledger::Item)
        {
          record_type: "ledger_item", id: target.id, url: ledger_item_path(target),
          comments: RecordSerializer.comments(target, context:),
          tags: RecordSerializer.tags(target, context:),
        }
      elsif Records::TYPES.values.any? { |model, *| target.is_a?(model) }
        RecordSerializer.serialize_detail(target, context:)
      end
    end

  end
end
