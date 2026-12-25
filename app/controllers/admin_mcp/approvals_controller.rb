# frozen_string_literal: true

module AdminMcp
  class ApprovalsController < ApplicationController
    protect_from_forgery with: :exception

    layout "admin_mcp"
    before_action :load_batch

    def show
      items = @batch.items.order(:position).to_a
      @items = items.filter_map do |item|
        target = review_target(item)
        requested = ActionBatch.requested_parameters(item)
        references = item.parameters.fetch("step_references", {})
        current_summary = if @batch.action? && @batch.pending? && references.empty?
                            ActionRegistry.summarize_item(action_name: item.action_name, target:, parameters: requested)
                          end
        funding_step = ActionBatch.funding_step(items, item)&.position&.next if item.action_name == "create_organization" && requested["unfreeze"]
        workspaces = ActionRegistry.eligible_workspaces_for_verification if @batch.pending? && item.action_name == "bulk_verify_workspaces"
        live = live_state(target, action_name: item.action_name)
        if item.action_name == "create_raw_transaction"
          live = { record_type: "Bank ledger", url: raw_transactions_admin_index_path(unique_bank_identifier: requested.fetch("unique_bank_identifier")) }
        end
        provider_mode = ActionRegistry.live_provider_mode(item.action_name, target, requested) if @batch.pending?
        { item:, live:, requested:, current_summary:, funding_step:, workspaces:, provider_mode:,
          action_state: review_state(item, target, requested, workspaces:), demo: provider_mode == "demo_adapter",
          organizations: live_organizations(item, target, requested, references)
        }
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

    def review_target(item)
      ActionBatch.review_target!(@batch, item, current_user, user_session: current_session)
    rescue Authz::NotAuthorized, ActiveRecord::RecordNotFound, ArgumentError, KeyError
      raise unless @batch.action? && !@batch.pending? && @batch.approved_by_user_id == current_user.id

      nil
    end

    def review_state(item, target, requested, workspaces:)
      if workspaces
        reviewed_count = item.parameters.fetch("reviewed_facts")["workspace_count"]
        current_count = workspaces.size
        state = { "eligible_workspaces_awaiting_verification" => current_count }
        state["reviewed_workspace_count"] = reviewed_count if reviewed_count != current_count
        return state
      end

      if item.action_name == "create_raw_transaction"
        return { "known_bank_identifier" => HashedTransaction.exists?(unique_bank_identifier: requested["unique_bank_identifier"]) }
      end

      return {} unless @batch.action? && target&.persisted?

      context = Context.new(connection: @batch.connection, user: current_user)
      return {} unless live_state_visible?(target, context)

      state = if item.action_name == "create_disbursement"
                {}
              else
                ActionRegistry.state(item.action_name, target, requested).except("email", "content", "public_message", "updated_at")
              end
      case item.action_name
      when "bulk_map_canonical_transactions"
        state.delete("transaction_mappings")
        state["transactions"] = ActionRegistry.bulk_mapping_records(requested).filter_map { |record| transaction_label(record, context) }.join("; ")
      when "assign_canonical_transaction"
        state.delete("organization_id")
        state.delete("primary_ledger_id")
        current_organization = target.event
        state["current_organization"] = current_organization.name if current_organization && Records.readable?(current_organization, context:)
        destination = Event.find_by(id: requested["event_id"])
        state["destination_organization"] = destination.name if destination && Records.readable?(destination, context:)
      when "create_ledger_audit_task"
        state.delete("flagged_task_id")
        state["transaction"] = transaction_label(target, context)
      when "claim_point_of_contact"
        state.delete("point_of_contact_id")
        state["point_of_contact"] = target.point_of_contact&.name
      when "approve_check", "send_real_time_ach", "send_wire", "approve_wise_transfer", "send_paypal_transfer"
        if context.staff_read?
          state["recipient_email"] = target.recipient_email
          state["memo"] = target.try(:memo) || target.try(:payment_for)
          state["recipient_address"] = target.address if target.is_a?(IncreaseCheck)
          if target.is_a?(Wire)
            state["recipient_address"] = target.slice(:address_line1, :address_line2, :address_city, :address_state, :address_postal_code, :recipient_country).values.compact_blank.join(", ")
            state["bic_code"] = target.bic_code
          end
          state["account_number"] = target.account_number if target.is_a?(Wire) || target.is_a?(AchTransfer)
          state["routing_number"] = target.routing_number if target.is_a?(AchTransfer)
        end
      when "resend_contract"
        state["recipient_email"] = target.parties.find(requested.fetch("party_id")).email
      end
      case target
      when Event
        state.merge!("archived" => target.hidden?, "financially_frozen" => target.financially_frozen?)
        if item.action_name == "replace_event_groups"
          state.delete("group_ids")
          state["current_groups"] = Event::GroupMembership.where(event: target).includes(:group).map { |membership| membership.group.name }.join(", ")
          state["proposed_groups"] = (Event::Group.where(id: requested.fetch("event_group_ids")).pluck(:name) + [requested["new_event_group_name"]].compact_blank).join(", ")
        end
      when WiseTransfer
        state["proposed_usd_amount_cents"] = requested["usd_amount_cents"] if requested.key?("usd_amount_cents")
      when CardGrant
        state["issued_card_status"] = target.stripe_card&.stripe_status || "Not issued"
      when Reimbursement::Report
        if item.action_name.in?(%w[retry_reimbursement_payout reverse_reimbursement_payout])
          state = { "payout_status" => target.payout_holding&.aasm_state, "payout_amount_cents" => target.payout_holding&.amount_cents }
        end
      when Reimbursement::Expense
        destination = Reimbursement::Report.find_by(id: requested["report_id"])
        if destination && context.allowed_to_read?(destination)
          state.merge!("destination_currency" => destination.currency, "destination_status" => destination.aasm_state)
        end
      when Contract
        state["parties"] = target.parties.map { |party| [party.role, party.user&.name].compact.join(": ") }.join(", ")
        state["organization"] = target.event_name
      when Event::Group
        state.delete("organization_ids")
        state["organizations"] = Event.where(id: target.memberships.select(:event_id)).select { |event| Records.readable?(event, context:) }.map(&:name).join(", ")
      when Admin::LedgerAudit::Task
        state.delete("ledger_item_id")
        state.delete("reviewer_id")
        state.delete("audit_id")
        state["reviewer"] = target.reviewer&.name
        state["transaction"] = transaction_label(target.ledger_item || target.hcb_code&.ledger_item, context)
      when OrganizerPositionDeletionRequest
        state.delete("assignee_id")
        state["assignee"] = target.assignee&.name
        state["organizer"] = target.organizer_position.user.name
      end
      state
    end

    def transaction_label(record, context)
      return unless record && Records.readable?(record, context:)

      [Money.from_cents(record.amount_cents, "USD").format, record.try(:memo) || record.try(:smart_memo)].compact.join(" · ")
    end

    def load_batch
      authorize! current_user, to: :show?
      raise Authz::Forbidden if current_session.impersonated? || current_user.locked?

      @batch = ApprovalBatch.find(params[:id])
      response.headers["Cache-Control"] = "no-store"
    end

    def live_state(target, action_name: nil)
      return unless target&.persisted?

      context = Context.new(connection: @batch.connection, user: current_user)
      return unless live_state_visible?(target, context)

      target = target.commentable if target.is_a?(Comment)
      return unless live_state_visible?(target, context)

      case target
      when OrganizerPosition
        {
          record_type: "organizer_position", id: target.id, url: event_team_path(target.event, anchor: helpers.dom_id(target)), name: target.user.name,
          status: target.deleted? ? "removed" : target.role,
        }
      when GSuite
        { record_type: "workspace", id: target.id, url: g_suite_path(target), name: target.domain, status: target.aasm_state }
      when CheckDeposit
        {
          record_type: "check_deposit", id: target.id, url: admin_check_deposit_path(target.id), status: target.increase_status,
          amount_cents: target.amount_cents,
        }
      when StripeCard
        { record_type: "stripe_card", id: target.id, url: stripe_card_path(target), status: target.stripe_status }
      when Payment
        {
          record_type: "payment", url: payment_path(target), status: target.aasm_state,
          amount_cents: target.amount_cents, currency: target.currency, payee_name: target.payee.display_name,
        }
      when OrganizerPositionDeletionRequest
        { record_type: "organizer_removal_request", url: organizer_position_deletion_request_path(target), name: target.organizer_position.user.name, status: target.status }
      when StripeCard::PersonalizationDesign
        { record_type: "card_design", url: stripe_cards_personalization_design_path(target), status: target.stripe_status }
      when RecurringDonation
        url = if context.staff_read?
                recurring_donations_admin_index_path(recurring_donation_id: target.id)
              elsif target.url_hash.present?
                recurring_donation_path(target.url_hash)
              end
        { record_type: "recurring_donation", id: target.id, url:, status: target.stripe_status, amount_cents: target.amount, currency: "USD" }
      when Event::Group
        { record_type: "event_group", id: target.id, url: statement_of_activity_admin_event_group_path(target), name: target.name }
      when Admin::LedgerAudit::Task
        { record_type: "ledger_audit_task", id: target.id, url: admin_ledger_audits_task_path(target), status: target.status }
      when Referral::Program
        { record_type: "referral_program", id: target.id, url: referral_programs_admin_index_path(anchor: helpers.dom_id(target)), name: target.name }
      when Sponsor
        { record_type: "sponsor", id: target.id, url: sponsor_path(target), name: target.name }
      when OrganizerPositionInvite
        url = if context.authz.allowed_to?(:show?, target)
                organizer_position_invite_path(target)
              else
                event_team_path(target.event, anchor: helpers.dom_id(target))
              end
        { record_type: "organizer_position_invite", id: target.id, url:, status: ActionRegistry.invitation_pending?(target) ? "pending" : "not pending" }
      when Ledger::Item
        {
          record_type: "ledger_item", id: target.id, url: ledger_item_path(target),
          comments: RecordSerializer.comments(target, context:),
          tags: RecordSerializer.tags(target, context:),
        }
      when Reimbursement::Report
        detail = RecordSerializer.serialize_detail(target, context:)
        if action_name.in?(%w[retry_reimbursement_payout reverse_reimbursement_payout])
          detail.except(:status, :amount_cents)
        else
          detail
        end
      when HcbCode
        live_state(target.ledger_item) if target.ledger_item
      when Reimbursement::Expense
        {
          record_type: "reimbursement_expense", id: target.id, url: reimbursement_report_path(target.report),
          status: target.aasm_state, amount_cents: target.amount_cents, currency: target.report.currency, name: target.report.user.name
        }
      when Tag
        { record_type: "tag", id: target.id, name: target.label, url: edit_event_path(target.event, tab: :tags) }
      else
        if Records::TYPES.values.any? { |model, *| target.is_a?(model) }
          detail = RecordSerializer.serialize_detail(target, context:)
          detail[:url] = event_admin_event_groups_path(target) if action_name == "replace_event_groups"
          if action_name.in?(%w[unmap_canonical_transaction link_wise_to_canonical_transaction])
            detail[:url] = transaction_admin_path(target)
          end
          detail[:amount_cents] ||= detail[:item_amount_cents] if action_name.in?(%w[archive_invoice unarchive_invoice])
          if action_name.in?(%w[resend_contract reissue_contract void_contract add_contract_comment])
            detail[:url] = contracts_admin_index_path(contract_id: target.id)
            detail[:name] = "Contract ##{target.id}"
          end
          detail[:tags] = RecordSerializer.tags(target, context:) unless detail.key?(:tags)
          detail
        end
      end
    end

    def live_state_visible?(target, context)
      case target
      when Contract then Records.readable?(target, context:)
      when OrganizerPosition then Records.readable?(target.event, context:)
      when OrganizerPositionInvite then Records.readable?(target.event, context:)
      when RecurringDonation then context.authz.allowed_to?(:cancel_for_donor?, target) && Records.readable?(target.event, context:)
      when IncreaseCheck then context.authz.allowed_to?(:view_processing_tools?, target)
      when WiseTransfer, PaypalTransfer then Records.readable?(target, context:)
      when Event::Group, Admin::LedgerAudit::Task then context.staff_write?
      when Referral::Program then context.staff_read?
      when Reimbursement::Expense then context.authz.allowed_to?(:show?, target.report)
      else context.authz.allowed_to?(:show?, target)
      end
    end

    def live_organizations(item, target, requested, references)
      events = case item.action_name
               when "create_disbursement"
                 destination = Event.find(requested["destination_event_id"] || requested["event_id"]) unless references.key?("destination_event_id") || references.key?("event_id")
                 { "Source organization" => target, "Destination organization" => destination }
               when "approve_disbursement", "cancel_disbursement", "update_disbursement_category", "fulfill_disbursement"
                 { "Source organization" => target&.source_event, "Destination organization" => target&.event }
               when "approve_ach_transfer", "reject_ach_transfer", "send_wire", "reject_wire", "approve_workspace",
                    "submit_check_deposit", "reject_check_deposit", "remove_user_from_organization"
                 { "Source organization" => target&.event }
               when "add_contract_comment", "void_contract", "resend_contract"
                 { "Organization" => target&.event }
               when "link_wise_to_canonical_transaction"
                 { "Current organization" => target&.event, "Destination organization" => WiseTransfer.find_by(id: requested["wise_transfer_id"])&.event }
               when "move_reimbursement_expense"
                 { "Current organization" => target&.report&.event, "Destination organization" => Reimbursement::Report.find_by(id: requested["report_id"])&.event }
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
