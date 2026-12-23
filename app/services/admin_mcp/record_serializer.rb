# frozen_string_literal: true

module AdminMcp
  module RecordSerializer
    module_function

    def serialize_summary(record, context:)
      type = Records.type_for(record)
      _, _, status, path = Records.definition(type)
      data = summary_fields(record, context:)
      untrusted = data.keys & %i[name mission description memo purpose message recipient_name]
      data.merge(
        record_type: type, id: record.id, url: Rails.application.routes.url_helpers.public_send(path, record),
        status: status && record.public_send(status), _untrusted_content_fields: untrusted.map(&:to_s),
        _hidden_fields: SensitiveFields.hidden_fields(record, context:)
      )
    end

    def serialize_detail(record, context:)
      summary = serialize_summary(record, context:)
      detail = detail_fields(record, context:)
      markers = detail.keys & %i[comments tags organizers organizations event source_event destination_event transfer_history recent_transactions creator requested_by fulfilled_by processor recipient sender reviewer author collected_by approval_attempts]
      summary.merge(detail).merge(_untrusted_content_fields: summary[:_untrusted_content_fields] + markers.map(&:to_s))
    end

    def summary_fields(record, context:)
      case record
      when Event
        data = { name: record.name, mission: record.description, description: record.description }
        if context.authz.allowed_to?(:view_as_team?, record) || record.is_public?
          data.merge!(balance_cents: record.balance_v2_cents, recent_activity_count: record.canonical_transactions.where(date: 30.days.ago.to_date..Date.current).count)
        end
        data
      when AchTransfer then { amount_cents: record.amount, memo: record.payment_for, recipient_name: record.recipient_name }
      when Disbursement then { amount_cents: record.amount, memo: record.name }
      when CanonicalTransaction then { amount_cents: record.amount_cents, memo: record.custom_memo.presence || record.memo, date: record.date }
      when CardGrant then { amount_cents: record.amount_cents, purpose: record.purpose }
      when Reimbursement::Report then { amount_cents: record.amount_cents, name: record.name, currency: record.currency }
      when Donation then { amount_cents: record.amount, message: record.message }
      when User then { name: record.name, role: record.access_level }
      end
    end

    def detail_fields(record, context:)
      case record
      when Event then event_detail(record, context:)
      when User then user_detail(record, context:)
      when Disbursement then disbursement_detail(record, context:)
      when AchTransfer
        {
          event: visible_summary(record.event, context:), creator: visible_summary(record.creator, context:),
          processor: visible_summary(record.processor, context:), approval_attempts: approval_attempts(record, context:), comments: comments(record, context:),
        }
      when CanonicalTransaction
        code = record.ledger_item || record.local_hcb_code
        {
          event: visible_summary(record.event, context:), author: visible_summary(code&.author, context:),
          comments: comments(code, context:), tags: tags(code, context:),
        }
      when CardGrant
        {
          event: visible_summary(record.event, context:), sender: visible_summary(record.sent_by, context:),
          recipient: visible_summary(record.user, context:), comments: comments(record, context:), tags: tags(record.disbursement&.ledger_item, context:),
        }
      when Reimbursement::Report
        payout = record.payout_holding&.ach_transfer || record.payout_holding&.wise_transfer
        {
          event: visible_summary(record.event, context:), creator: visible_summary(record.user, context:),
          reviewer: visible_summary(record.reviewer, context:), comments: comments(record, context:),
          tags: tags(payout&.ledger_item, context:),
        }
      when Donation
        code = record.ledger_item || HcbCode.find_by(hcb_code: record.hcb_code)
        {
          event: visible_summary(record.event, context:), collected_by: visible_summary(record.collected_by, context:),
          comments: comments(code, context:), tags: tags(code, context:),
        }
      end
    end

    def event_detail(event, context:)
      transactions = event.canonical_transactions.reorder(date: :desc, id: :desc)
      activity = visible_records(transactions, context:)
      pending_disbursements = Disbursement.pending.or(Disbursement.reviewing)
      pending_disbursements = pending_disbursements.where(event:).or(pending_disbursements.where(source_event: event))
      financial_counts = {
        pending_transfer_count: visible_records(event.ach_transfers.pending, context:).size + visible_records(pending_disbursements, context:).size,
        pending_reimbursement_count: visible_records(event.reimbursement_reports.pending, context:).size,
        card_grants_count: visible_records(event.card_grants, context:).size,
      }
      organizers = if context.authz.allowed_to?(:view_as_team?, event)
                     event.organizer_positions.includes(:user).filter_map do |position|
                       summary = visible_summary(position.user, context:)
                       summary&.merge(organization_role: position.role)
                     end
                   else
                     []
                   end
      financial_counts.merge(
        organizers:, recent_transactions: activity.first(10).map { |record| serialize_summary(record, context:) },
        recent_transactions_total_count: activity.size, tags: tags(event, context:), comments: comments(event, context:)
      )
    end

    def user_detail(user, context:)
      {
        organizations: user.events.distinct.filter_map { |event| visible_summary(event, context:) },
        card_grants_count: visible_records(user.card_grants, context:).size,
        reimbursement_reports_count: visible_records(user.reimbursement_reports, context:).size,
      }
    end

    def disbursement_detail(record, context:)
      source = visible_summary(record.source_event, context:)
      destination = visible_summary(record.event, context:)
      history = if source && destination
                  pair = Disbursement.where(source_event_id: record.source_event_id, event_id: record.event_id)
                  pair = pair.or(Disbursement.where(source_event_id: record.event_id, event_id: record.source_event_id))
                  pair.where.not(id: record.id).order(id: :desc).each.lazy.filter_map { |transfer| visible_summary(transfer, context:) }.first(10)
                else
                  []
                end

      codes = []
      codes << record.outgoing_hcb_code if source
      codes << record.incoming_hcb_code if destination
      sides = HcbCode.where(hcb_code: codes).includes(:ledger_item).map { |code| code.ledger_item || code }
      threads = Comment.where(commentable: [record, *sides])
      {
        source_event: source, destination_event: destination, transfer_history: history,
        requested_by: visible_summary(record.requested_by, context:), fulfilled_by: visible_summary(record.fulfilled_by, context:),
        comments: serialize_comments(threads, context:),
      }
    end

    def approval_attempts(record, context:)
      return [] unless context.staff_read?

      record.approval_attempts.order(created_at: :desc).limit(10).map do |attempt|
        { result: attempt.result, denial_reason: attempt.denial_reason, created_at: attempt.created_at, user: visible_summary(attempt.user, context:) }
      end
    end

    def visible_summary(record, context:)
      serialize_summary(record, context:) if record && Records.readable?(record, context:)
    end

    def visible_records(relation, context:)
      relation.select { |record| context.allowed_to_read?(record) }
    end

    def comments(record, context:)
      return [] unless record.respond_to?(:all_comments)

      serialize_comments(record.all_comments, context:)
    end

    def serialize_comments(threads, context:)
      visible = threads.reorder(created_at: :desc, id: :desc).each.lazy.select do |comment|
        context.authz.allowed_to?(:show?, comment)
      end.first(10)
      mcp_ids = AuditLog.where(action_name: %w[add_internal_comment add_internal_note], target_type: "Comment", target_id: visible.map(&:id)).pluck(:target_id).to_set
      visible.map do |comment|
        { id: comment.id, content: comment.content, admin_only: comment.admin_only?, created_at: comment.created_at, added_by_mcp: mcp_ids.include?(comment.id) }
      end
    end

    def tags(record, context:)
      return [] unless record.respond_to?(:tags)

      item = record.is_a?(Ledger::Item) ? record : record.try(:ledger_item)
      added_at = if item
                   AuditLog.where(action_name: "add_tag", target_type: "Ledger::Item", target_id: item.id, undone_at: nil)
                           .pluck(:after_state).group_by { |state| state["tag_id"] }
                 else
                   {}
                 end
      tagged_at = item ? item.ledger_item_tags.pluck(:tag_id, :created_at).to_h : {}
      record.tags.select { |tag| context.allowed_to_read?(tag) }.map do |tag|
        by_mcp = added_at.fetch(tag.id, []).any? { |state| state["tagged_at"] == tagged_at[tag.id]&.iso8601(6) }
        { id: tag.id, label: tag.label, added_by_mcp: by_mcp }
      end
    end

  end
end
