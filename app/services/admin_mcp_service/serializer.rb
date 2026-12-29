# frozen_string_literal: true

module AdminMcpService
  # Serializes HCB records into a consistent, prompt-injection-safe envelope:
  # - `facts`: HCB-owned structured attributes & computed values
  # - `untrusted_content`: user-generated or external text (North Star #3, Check #3)
  # - `redacted_fields`: explicit markers for R7 sensitive fields hidden pending approval
  # - `hcb_url`: direct dashboard link so every claim can be checked (C5)
  # - `context`: hydrated related context when requested (C1, C2, C3)
  # - `agent_modified_indicators`: flags any tags/comments added via MCP (A6)
  class Serializer
    def initialize(context:, resource_def:)
      @context = context
      @resource_def = resource_def
      @recent_mcp_requests = nil
      @admin_transfer_limit_checked = false
      @admin_has_transfer_limit = false
    end

    def serialize_many(records, lens: "summary")
      batch_ctx = precompute_batch_context(records, lens)
      records.map { |r| serialize_one(r, lens:, batch_ctx:) }
    end

    def serialize_one(record, lens: "detail", batch_ctx: nil)
      model_class = record.class
      policy_class = @resource_def.policy_class || FieldClassifier.policy_class_for(model_class)
      granted_sensitive = @context.active_sensitive_fields_for(record)

      facts = {}
      untrusted_content = {}
      redacted_fields = []

      fields_to_emit = select_fields(record, lens)

      fields_to_emit.each do |field|
        fname = field.to_s
        classification = FieldClassifier.classify(model_class, fname, policy_class:)

        case classification
        when :forbidden
          next # R2: never emit, never even hint at credential values
        when :sensitive
          if FieldClassifier.viewer_may_see_sensitive?(context: @context, record:, field_name: fname, policy_class:)
            if granted_sensitive.include?(fname)
              val = safe_read_attribute(record, fname)
              facts[fname] = val
              facts["#{fname}_provenance"] = "sensitive_approved_grant"
            else
              redacted_fields << {
                field: fname,
                status: "redacted_sensitive",
                reason: "Sensitive data is hidden until a human approves sharing it in HCB (R7).",
                request_with: {
                  op: "reveal_sensitive",
                  resource: @resource_def.name,
                  id: public_or_db_id(record),
                  fields: [fname]
                }
              }
            end
          else
            redacted_fields << {
              field: fname,
              status: "restricted_by_role",
              reason: "Your current role (#{@context.effective_role}) cannot view this sensitive field in HCB."
            }
          end
        when :ugc
          val = safe_read_attribute(record, fname)
          untrusted_content[fname] = val unless val.nil?
        else
          val = safe_read_attribute(record, fname)
          facts[fname] = format_value(val)
        end
      end

      # Merge curated computed facts (Ruby-calculated balances, states, counts)
      add_computed_facts(record, facts, untrusted_content, lens)

      result = {
        resource: @resource_def.name,
        id: public_or_db_id(record),
        db_id: record.id,
        hcb_url: @resource_def.url_builder.call(record, @context.base_url),
        facts:,
        untrusted_content:
      }

      result[:redacted_fields] = redacted_fields if redacted_fields.any?

      if lens == "review_context"
        result[:context] = build_review_context(record, batch_ctx)
      elsif lens == "detail"
        extra = build_detail_context(record)
        result[:context] = extra if extra.present?
      end

      indicators = agent_modified_indicators(record)
      result[:agent_modified_indicators] = indicators if indicators.any?

      result
    end

    private

    def select_fields(record, lens)
      if lens == "summary" && @resource_def.default_columns.any?
        @resource_def.default_columns.first(12)
      elsif @resource_def.default_columns.any?
        (@resource_def.default_columns + record.class.column_names).uniq
      else
        record.class.column_names
      end
    end

    def safe_read_attribute(record, fname)
      return nil unless record.respond_to?(fname)

      record.public_send(fname)
    rescue
      nil
    end

    def format_value(val)
      case val
      when Time, ActiveSupport::TimeWithZone then val.iso8601
      when Date then val.iso8601
      when BigDecimal then val.to_f
      else val
      end
    end

    def public_or_db_id(record)
      record.try(:public_id).presence || record.try(:hashid).presence || record.id.to_s
    end

    def add_computed_facts(record, facts, untrusted_content, _lens)
      case record
      when Event
        facts["balance_cents"] = record.try(:balance_v2_cents)
        facts["available_balance_cents"] = record.try(:balance_available_v2_cents)
        facts["financially_frozen"] = record.try(:financially_frozen?)
        facts["organizer_count"] = record.organizer_positions.count
        if @context.effective_user.auditor?
          facts["event_tags"] = record.event_tags.pluck(:name)
        end
        untrusted_content["mission_or_description"] = record.try(:description) if record.try(:description).present?
      when Disbursement
        facts["amount_cents"] = record.amount
        facts["aasm_state"] = record.aasm_state
        facts["source_event_slug"] = record.source_event&.slug
        facts["destination_event_slug"] = record.destination_event&.slug
        if @context.effective_user.admin?
          facts["may_approve_preview"] = preview_may_approve(record, record.amount.to_i)
        end
      when AchTransfer
        facts["amount_cents"] = record.amount
        facts["aasm_state"] = record.aasm_state
        facts["event_slug"] = record.event&.slug
        if @context.effective_user.admin?
          facts["may_approve_preview"] = preview_may_approve(record, record.amount.to_i)
        end
      when CardGrant
        facts["has_restrictions"] = ResourceRegistry.grant_restricted?(record)
        facts["event_slug"] = record.event&.slug
      when User
        facts["is_admin"] = record.admin?
        facts["is_auditor"] = record.auditor?
        facts["locked"] = record.locked?
        facts["organization_count"] = record.organizer_positions.count
      end
    end

    def preview_may_approve(transfer, amount_cents)
      unless @admin_transfer_limit_checked
        @admin_has_transfer_limit = Governance::Admin::Transfer::Limit.exists?(user: @context.effective_user)
        @admin_transfer_limit_checked = true
      end
      return false unless @admin_has_transfer_limit

      GovernanceService::Admin::Transfer::Approval.new(
        transfer:,
        amount_cents:,
        user: @context.effective_user
      ).may_approve?
    rescue
      false
    end

    # Precomputes org stats, summaries, and org-pair transfer history in batch so reviewing
    # 20 transfers takes 1 tool call AND O(1) SQL queries instead of N+1 (C2, C3).
    def precompute_batch_context(records, lens)
      return {} unless records.any?

      # Preload recent completed MCP requests once for the entire batch (A6 indicators)
      @recent_mcp_requests ||= changes_for(records)

      return {} unless lens == "review_context"

      if records.first.is_a?(Disbursement)
        event_ids = records.flat_map { |d| [d.source_event_id, d.event_id] }.compact.uniq
        events_by_id = Event.where(id: event_ids).includes(:event_tags).index_by(&:id)
        users_by_id = User.where(id: records.flat_map { |d| [d.requested_by_id, d.fulfilled_by_id] }.compact.uniq).index_by(&:id)

        pair_counts = Disbursement
                      .where(source_event_id: event_ids, event_id: event_ids)
                      .group(:source_event_id, :event_id)
                      .pluck(:source_event_id, :event_id, Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(amount), 0)"), Arel.sql("MAX(created_at)"))
                      .each_with_object({}) do |(src, dst, cnt, total, last_at), h|
                        h[[src, dst]] = { count: cnt, total_cents: total.to_i, last_transfer_at: last_at&.iso8601 }
                      end

        recent_outgoing = Disbursement.where("created_at >= ?", 30.days.ago).where(source_event_id: event_ids).group(:source_event_id).count
        recent_incoming = Disbursement.where("created_at >= ?", 30.days.ago).where(event_id: event_ids).group(:event_id).count

        # Memoize org summaries once per unique org across the batch!
        org_summaries = {}
        events_by_id.each do |eid, ev|
          org_summaries[eid] = summarize_org_for_context(ev, recent_out: recent_outgoing[eid].to_i, recent_in: recent_incoming[eid].to_i)
        end

        { events_by_id:, users_by_id:, pair_counts:, org_summaries: }
      elsif records.first.is_a?(AchTransfer)
        event_ids = records.map(&:event_id).compact.uniq
        events_by_id = Event.where(id: event_ids).includes(:event_tags).index_by(&:id)
        org_summaries = events_by_id.transform_values { |ev| summarize_org_for_context(ev) }
        { events_by_id:, org_summaries: }
      else
        {}
      end
    end

    # C1 & C2: Hydrates everything an admin needs to judge a record without follow-up calls.
    def build_review_context(record, batch_ctx = nil)
      case record
      when Disbursement
        events_by_id = batch_ctx&.dig(:events_by_id) || Event.where(id: [record.source_event_id, record.event_id].compact).includes(:event_tags).index_by(&:id)
        users_by_id = batch_ctx&.dig(:users_by_id) || User.where(id: [record.requested_by_id, record.fulfilled_by_id].compact).index_by(&:id)

        src = events_by_id[record.source_event_id]
        dst = events_by_id[record.event_id]
        requester = users_by_id[record.requested_by_id]

        pair_history = if batch_ctx&.dig(:pair_counts)
                         forward = batch_ctx[:pair_counts][[record.source_event_id, record.event_id]] || { count: 0, total_cents: 0, last_transfer_at: nil }
                         reverse = batch_ctx[:pair_counts][[record.event_id, record.source_event_id]] || { count: 0, total_cents: 0, last_transfer_at: nil }
                         { source_to_destination: forward, destination_to_source: reverse }
                       else
                         fwd_rel = Disbursement.where(source_event_id: record.source_event_id, event_id: record.event_id)
                         rev_rel = Disbursement.where(source_event_id: record.event_id, event_id: record.source_event_id)
                         {
                           source_to_destination: { count: fwd_rel.count, total_cents: fwd_rel.sum(:amount).to_i, last_transfer_at: fwd_rel.maximum(:created_at)&.iso8601 },
                           destination_to_source: { count: rev_rel.count, total_cents: rev_rel.sum(:amount).to_i, last_transfer_at: rev_rel.maximum(:created_at)&.iso8601 }
                         }
                       end

        {
          source_organization: batch_ctx&.dig(:org_summaries, record.source_event_id) || summarize_org_for_context(src),
          destination_organization: batch_ctx&.dig(:org_summaries, record.event_id) || summarize_org_for_context(dst),
          history_between_organizations: pair_history,
          requester: if requester
                       {
                         id: requester.try(:public_id) || requester.id,
                         untrusted_name: requester.name,
                         on_source_team: src.present? && Authz::Membership.role_at_least?(requester, src, :reader),
                         on_destination_team: dst.present? && Authz::Membership.role_at_least?(requester, dst, :reader),
                         hcb_url: ResourceRegistry.build_hcb_url(requester, @context.base_url)
                       }
                     else
                       nil
                     end
        }
      when AchTransfer
        events_by_id = batch_ctx&.dig(:events_by_id) || Event.where(id: [record.event_id].compact).includes(:event_tags).index_by(&:id)
        org = events_by_id[record.event_id]
        prior_to_recipient = AchTransfer.where(event_id: record.event_id, recipient_name: record.recipient_name).where.not(id: record.id)

        {
          organization: summarize_org_for_context(org),
          prior_transfers_to_recipient: {
            count: prior_to_recipient.count,
            total_cents: prior_to_recipient.sum(:amount).to_i
          }
        }
      when Event
        build_org_review_context(record)
      when User
        build_user_review_context(record)
      else
        build_detail_context(record)
      end
    end

    def summarize_org_for_context(org, recent_out: nil, recent_in: nil)
      return { status: "missing_or_deleted" } if org.nil?
      unless @context.allowed_to?(:show?, org)
        return { id: org.try(:public_id) || org.id, status: "hidden_by_permissions", reason: "Your current role/scope cannot view this organization." }
      end

      {
        id: org.try(:public_id) || org.id,
        slug: org.slug,
        hcb_url: ResourceRegistry.build_hcb_url(org, @context.base_url),
        facts: {
          balance_cents: org.try(:balance_v2_cents),
          available_balance_cents: org.try(:balance_available_v2_cents),
          financially_frozen: org.try(:financially_frozen?),
          transparent: org.is_public?,
          demo_mode: org.demo_mode?,
          created_at: org.created_at&.iso8601,
          event_tags: @context.effective_user.auditor? ? org.event_tags.map(&:name) : nil,
          recent_30d_outgoing_disbursements: recent_out.nil? ? Disbursement.where(source_event_id: org.id).where("created_at >= ?", 30.days.ago).count : recent_out,
          recent_30d_incoming_disbursements: recent_in.nil? ? Disbursement.where(event_id: org.id).where("created_at >= ?", 30.days.ago).count : recent_in
        }.compact,
        untrusted_content: {
          name: org.name,
          mission_or_description: org.try(:description)
        }.compact
      }
    end

    def build_org_review_context(org)
      recent_disb = ResourceRegistry.authorized_relation(ResourceRegistry.find!("disbursements"), @context)
                                    .where("source_event_id = ? OR event_id = ?", org.id, org.id).order(created_at: :desc).limit(6).to_a
      positions = org.organizer_positions.includes(:user).limit(11).to_a
      more = {}
      more[:organizers] = "Open the organization’s team in HCB." if positions.size > 10
      more[:transfers] = "Fetch disbursements with this organization as source or destination." if recent_disb.size > 5
      {
        truncated: more.any?,
        how_to_get_more: more,
        organizers: positions.first(10).map do |pos|
          {
            user_id: pos.user&.try(:public_id) || pos.user_id,
            untrusted_name: pos.user&.name,
            role: pos.role,
            hcb_url: pos.user ? ResourceRegistry.build_hcb_url(pos.user, @context.base_url) : nil
          }
        end,
        recent_transfers_summary: recent_disb.first(5).map do |d|
          {
            id: d.try(:public_id) || d.id,
            amount_cents: d.amount,
            aasm_state: d.aasm_state,
            direction: d.source_event_id == org.id ? "outgoing" : "incoming",
            created_at: d.created_at.iso8601,
            hcb_url: ResourceRegistry.build_hcb_url(d, @context.base_url)
          }
        end,
        card_grant_count: org.card_grants.count,
        donation_count: org.donations.count
      }
    end

    def build_user_review_context(user_rec)
      positions = user_rec.organizer_positions.includes(:event).select { |p| p.event && @context.allowed_to?(:show?, p.event) }
      {
        truncated: positions.size > 15,
        how_to_get_more: positions.size > 15 ? "Open this user’s organizations in HCB." : nil,
        organizations: positions.first(15).map do |p|
          {
            id: p.event.try(:public_id) || p.event.id,
            slug: p.event.slug,
            untrusted_name: p.event.name,
            role: p.role,
            hcb_url: ResourceRegistry.build_hcb_url(p.event, @context.base_url)
          }
        end,
        card_grant_count: CardGrant.where(user_id: user_rec.id).count,
        recent_disbursements_requested: Disbursement.where(requested_by_id: user_rec.id).count
      }
    end

    def build_detail_context(record)
      ctx = {}
      if record.respond_to?(:event) && record.event.present?
        ctx[:organization] = summarize_org_for_context(record.event)
      end
      ctx
    end

    # Match the model and resolved target, including slug-based writes. Avoid a
    # global "last N" window that can hide an edit on a quiet organization.
    def changes_for(records)
      keys = records.map { |record| "#{record.class.base_class.name}:#{record.id}" }
      AdminMcp::Request.includes(:connection)
                       .where(status: %w[completed partially_failed undone])
                       .where("executed_at >= ?", 30.days.ago)
                       .where("EXISTS (SELECT 1 FROM jsonb_array_elements(steps) s WHERE s->>'affected_record' IN (?))", keys)
                       .order(executed_at: :desc).to_a
    end

    def agent_modified_indicators(record)
      return [] unless record.persisted?

      key = "#{record.class.base_class.name}:#{record.id}"
      (@recent_mcp_requests || changes_for([record])).filter_map do |req|
        matching = req.steps.select { |s| s["status"] == "completed" && !s["undone_at"] && s["affected_record"] == key }
        next if matching.empty?

        {
          request_uid: req.request_uid,
          actions: matching.pluck("action"),
          auto_executed: req.auto_executed?,
          agent_name: req.connection.name,
          executed_at: req.executed_at&.iso8601
        }
      end
    end

  end
end
