# frozen_string_literal: true

module AdminMcp
  module RecordSerializer
    UNTRUSTED_FIELDS = %i[
      name mission description memo purpose message recipient_name public_message instructions spending_controls merchant_name
      item_description suggested_memo accessibility_notes bank_name recipient_email payee_name expenses funding_source payment_for
      website_url political_description planning_duration affiliations event_groups event_applications referrer referral_code unspent_funds_policy
      comments tags organizers organizations event source_event destination_event transfer_history recent_transactions recent_activity
      creator requested_by fulfilled_by processor recipient sender reviewer author collected_by approval_attempts
      ledger_item pending_transfers sub_organizations history receipts paper_check display_name donor_name sponsor_name agreement_name
      title body domain depositor timeline
      manually_marked_as_paid_by last_frozen_by locked_by transfer_sides payout_timeline pending_reimbursements cardholder card_grant recent_activities
      counterparty_history card_grants stripe_cards payments_received payout_methods reimbursement_report_links change_history
    ].freeze
    STAFF_FIELDS = {
      "paypal_transfer"   => %i[memo],
      "stripe_card"       => %i[exp_month exp_year expiry card_type network spending_limit lifetime_spend_cents],
      "event_application" => %i[referral_code airtable_synced_at airtable_record_id airtable_status airtable_sync_status contract_status],
    }.freeze
    DisbursementExpansion = Struct.new(:histories, :event_summaries, :recent_transactions, :ledger_codes, :comments, keyword_init: true)

    module_function

    def serialize_summary(record, context:, expansion: nil)
      type = Records.type_for(record)
      _, _, status, = Records.definition(type)
      data = summary_fields(record, context:, expansion:)
      hidden_fields = data.delete(:_hidden_fields) || {}
      hidden_fields.merge!(enforce_field_visibility!(data, record, context:))
      if record.is_a?(User) && !context.authz.allowed_to?(:show?, record)
        hidden_fields.merge!(policy_markers(status: false, role: false))
      end
      untrusted = data.keys & UNTRUSTED_FIELDS
      data.merge(
        record_type: type, id: record.id, url: context.dashboard_url(Records.dashboard_path(record, context:)),
        status: (record.public_send(status) if status && (!record.is_a?(User) || context.authz.allowed_to?(:show?, record))),
        _untrusted_content_fields: untrusted.map(&:to_s),
        _hidden_fields: SensitiveFields.hidden_fields(record, context:).merge(hidden_fields)
      )
    end

    def serialize_detail(record, context:, expansion: nil)
      summary = serialize_summary(record, context:, expansion:)
      detail = detail_fields(record, context:, expansion:)
      hidden_fields = detail.delete(:_hidden_fields) || {}
      hidden_fields.merge!(enforce_field_visibility!(detail, record, context:))
      markers = detail.keys & UNTRUSTED_FIELDS
      summary.merge(detail).merge(
        _untrusted_content_fields: summary[:_untrusted_content_fields] | markers.map(&:to_s),
        _hidden_fields: summary[:_hidden_fields].merge(hidden_fields)
      )
    end

    def enforce_field_visibility!(data, record, context:)
      type = Records.type_for(record)
      protected_fields = SensitiveFields.rules(record).keys + SensitiveFields::DASHBOARD_ONLY.fetch(type, {}).keys
      protected_fields.each do |field|
        data.delete(field)
        data.delete(field.to_sym)
      end
      return {} if context.staff_read?

      STAFF_FIELDS.fetch(type, []).index_with do |field|
        data.delete(field)
        data.delete(field.to_s)
        hidden_marker("not_authorized")
      end.stringify_keys
    end

    def policy_markers(**visibility)
      visibility.each_with_object({}) do |(field, allowed), markers|
        markers[field.to_s] = hidden_marker("not_authorized") unless allowed
      end
    end

    def summary_fields(record, context:, expansion: nil)
      case record
      when Event
        data = { name: record.name, public_message: record.public_message }
        data.merge!(mission: record.description, description: record.description) if context.authz.allowed_to?(:view_as_team?, record)
        if context.authz.allowed_to?(:view_as_team?, record) || record.is_public?
          data.merge!(balance_cents: record.balance_v2_cents, recent_activity_count: record.canonical_transactions.where(date: 30.days.ago.to_date..Date.current).count)
        end
        data
      when AchTransfer then { amount_cents: record.amount, memo: record.payment_for, recipient_name: record.recipient_name }
      when Disbursement
        {
          amount_cents: record.amount, memo: record.name, created_at: record.created_at,
          source_event: event_summary(record.source_event, context:, expansion:),
          destination_event: event_summary(record.event, context:, expansion:),
          requested_by: visible_summary(record.requested_by, context:),
          _hidden_fields: association_markers(context, source_event: record.source_event, destination_event: record.event, requested_by: record.requested_by),
        }
      when CanonicalTransaction then { amount_cents: record.amount_cents, memo: record.custom_memo.presence || record.memo, date: record.date }
      when CardGrant then { amount_cents: record.amount_cents, purpose: record.purpose }
      when Reimbursement::Report then { amount_cents: record.amount_cents, name: record.name, currency: record.currency }
      when Donation then { amount_cents: record.amount, message: record.message }
      when User
        { name: record.name }.tap { |fields| fields[:role] = record.access_level if context.authz.allowed_to?(:show?, record) }
      when Invoice then { amount_cents: record.total, memo: record.memo, created_at: record.created_at }
      when Event::Application then { name: record.name, description: record.description, submitted_at: record.submitted_at }
      when Receipt
        {
          merchant_name: record.extracted_merchant_name, amount_cents: record.extracted_total_amount_cents,
          currency: record.extracted_currency, date: record.extracted_date, created_at: record.created_at,
        }
      when Contract then { contract_type: record.type, signed_at: record.signed_at, created_at: record.created_at }
      when Ledger::Item then ledger_summary(record, context:)
      when Check then { amount_cents: record.amount, memo: record.memo, payee_name: record.lob_address&.name, send_date: record.send_date, created_at: record.created_at }
      when IncreaseCheck then { amount_cents: record.amount, memo: record.memo, payee_name: record.recipient_name, created_at: record.created_at }
      when Wire, WiseTransfer, PaypalTransfer
        fields = { amount_cents: record.amount_cents, recipient_name: record.recipient_name, currency: record.try(:currency) || "USD" }
        fields[:memo] = record.payment_for unless record.is_a?(PaypalTransfer) && !context.staff_read?
        fields
      when CheckDeposit then { amount_cents: record.amount_cents, created_at: record.created_at }
      when StripeCard then { last4: record.last4, created_at: record.created_at }
      when Tax::Form then { form_type: record.form_type, entity_type: record.entity_type, completed_at: record.completed_at, created_at: record.created_at }
      when Announcement then { title: record.title, published_at: record.published_at, event_id: record.event_id }
      when Document then { name: record.name, category: record.category, event_id: record.event_id, created_at: record.created_at }
      when RecurringDonation
        { amount_cents: record.amount, donor_name: record.name(show_anonymous: context.authz.allowed_to?(:view_donor_details?, record.event)),
          event_id: record.event_id, created_at: record.created_at, canceled_at: record.canceled_at
}
      when GSuite then { domain: record.domain, max_accounts: record.max_accounts, event_id: record.event_id }
      end
    end

    def detail_fields(record, context:, expansion: nil)
      case record
      when Event then event_detail(record, context:)
      when User
        if context.authz.allowed_to?(:show?, record)
          user_detail(record, context:)
        else
          { _hidden_fields: policy_markers(created_at: false, audit_history: false, transfer_limit: false) }
        end
      when Disbursement then disbursement_detail(record, context:, expansion:)
      when AchTransfer
        item, code = ledger_panel_sources(record.hcb_code, record.ledger_item, context:)
        recipient_visible = context.authz.allowed_to?(:view_recipient_details?, record)
        hidden = association_markers(context, creator: record.creator, event: record.event, processor: record.processor)
        hidden.merge!(policy_markers(bank_name: recipient_visible))
        transfer_history(record, item, code, context:).merge(
          event: event_activity(record.event, context:), creator: visible_summary(record.creator, context:),
          _hidden_fields: hidden, bank_name: (record.bank_name if recipient_visible),
          sent_at: record.created_at, status_label: record.status_text,
          status_description: (record.status_text_long unless record.status == :scheduled && record.scheduled_on.nil?),
          processor: visible_summary(record.processor, context:),
          approval_attempts: approval_attempts(record, context:),
          counterparty_history: counterparty_history(record, context:),
          comments: serialize_comments(Comment.where(commentable: [record, item, code].compact), context:),
          tags: tags(item || code, context:)
        )
      when CanonicalTransaction
        item, code = ledger_panel_sources(record.hcb_code, record.ledger_item, context:)
        source = item || code
        {
          event: event_activity(record.event, context:), author: visible_summary(source&.author, context:),
          _hidden_fields: association_markers(context, author: source&.author, event: record.event),
          display_name: record.display_name, fee_payment: record.fee_payment?,
          comments: comments(source, context:), tags: tags(source, context:),
        }.merge(ledger_panel(record.hcb_code, item, code, context:))
      when CardGrant then card_grant_detail(record, context:)
      when Reimbursement::Report
        {
          event: event_activity(record.event, context:), creator: visible_summary(record.user, context:),
          _hidden_fields: association_markers(context, creator: record.user, reviewer: record.reviewer, event: record.event),
          reviewer: visible_summary(record.reviewer, context:), comments: comments(record, context:),
          timeline: reimbursement_timeline(record, context:),
          tags: tags(payout_ledger_item(record.payout_holding, context:), context:), submitted_at: record.submitted_at, reimbursed_at: record.reimbursed_at,
          payout_timeline: payout_timeline(record, context:),
          expenses_approved_count: record.expenses.approved.to_sum.count, expenses_total_count: record.expenses.to_sum.count,
          amount_approved_cents: record.amount_to_reimburse_cents, maximum_amount_cents: record.maximum_amount_cents,
          status_label: record.reimbursed? && !record.payout_holding ? record.aasm_state.humanize : record.status_text,
          expenses: record.expenses.includes(:approved_by).order(:expense_number, :id).map do |expense|
            {
              id: expense.id, description: expense.description, memo: expense.memo, amount_cents: expense.amount_cents,
              date: expense.created_at.to_date, date_basis: "record_created_at", category: expense.transaction_category_slug,
              approved: expense.approved?, approver_id: expense.approved_by_id, approver_name: expense.approved_by&.initial_name,
            }
          end,
        }.tap do |fields|
          if context.authz.allowed_to?(:view_admin_tools?, :staff)
            details = record.payout_method&.details
            fields.merge!(payout_method_configured: details.present?, payout_method_label: details&.title_kind || "No payout method configured")
          end
        end
      when Donation
        item, code = ledger_panel_sources(record.hcb_code, record.ledger_item, context:)
        {
          event: visible_summary(record.event, context:), collected_by: visible_summary(record.collected_by, context:),
          _hidden_fields: association_markers(context, event: record.event, collected_by: record.collected_by),
          comments: comments(item || code, context:), tags: tags(item || code, context:),
          donor_name: record.name(show_anonymous: context.authz.allowed_to?(:view_donor_details?, record)),
          anonymous: record.anonymous?, in_person: record.in_person?, donated_at: record.donated_at,
          amount_received_cents: record.amount_received, status_label: record.state_text,
        }.merge(ledger_panel(record.hcb_code, item, code, context:))
      when Check, IncreaseCheck
        item, code = ledger_panel_sources(record.hcb_code, record.ledger_item, context:)
        creator = record.try(:creator) || record.try(:user)
        transfer_history(record, item, code, context:).merge(
          event: event_activity(record.event, context:), creator: visible_summary(creator, context:),
          _hidden_fields: association_markers(context, creator:, event: record.event),
          payment_for: record.payment_for, approved_at: record.approved_at,
          expected_delivery_date: record.try(:expected_delivery_date),
          comments: comments(item || code, context:), tags: tags(item || code, context:),
          paper_check: {
            check_number: record.check_number&.to_s, date: record.try(:send_date) || record.created_at,
            recipient_name: record.is_a?(Check) ? record.lob_address&.name : record.recipient_name,
            amount_cents: record.amount, memo: record.memo, status: record.is_a?(Check) ? record.status_text : record.state_text,
          }
        )
      when Ledger::Item
        fields = {
          author: visible_summary(record.author, context:), comments: comments(record, context:),
          _hidden_fields: association_markers(context, author: record.author),
          tags: tags(record, context:), receipts: record.receipts.filter_map { |receipt| visible_summary(receipt, context:) },
          receipt_required: record.receipt_required?, receipt_count: record.receipt_count,
        }
        fields.merge!(card_charge_chart_fields(record, context:, hidden: fields.fetch(:_hidden_fields)))
      when Wire, WiseTransfer, PaypalTransfer, CheckDeposit
        fields = transfer_detail(record, context:)
        fields[:approved_at] = record.approved_at if record.respond_to?(:approved_at)
        dashboard_visible = !record.is_a?(CheckDeposit) && Records.transfer_dashboard_visible?(record, context:)
        recipient_details = context.staff_read? || dashboard_visible
        sender = fields[:requested_by]
        if !sender && dashboard_visible && record.user && context.record_in_scope?(record.user)
          sender = { name: record.user.initial_name, _untrusted_content_fields: ["name"] }
          fields[:_hidden_fields].delete("sender")
        end
        case record
        when Wire
          if recipient_details
            fields.merge!(sender:, memo: record.memo, purpose: record.payment_for, recipient_country: record.recipient_country)
          end
        when WiseTransfer
          fields[:usd_amount_cents] = record.usd_amount_cents_or_quoted
          if recipient_details
            fields.merge!(sender:, purpose: record.payment_for, recipient_country: record.recipient_country)
          end
        when PaypalTransfer
          fields.merge!(sender:, purpose: record.payment_for) if recipient_details
          fields[:memo] = record.memo if context.staff_read?
        when CheckDeposit
          fields[:depositor] = fields[:requested_by]
          fields[:_hidden_fields].merge!(association_markers(context, depositor: record.created_by))
          if context.authz.allowed_to?(:show?, record)
            routes = Rails.application.routes.url_helpers
            original = context.authz.allowed_to?(:view_image?, record)
            fields[:images_blurred] = !original
            fields[:images] = %i[front back].select { |side| record.public_send(side).attached? }.index_with do |side|
              path = if original
                       routes.rails_blob_path(record.public_send(side), only_path: true)
                     else
                       routes.blurred_image_event_check_deposit_path(record.event, record, side:)
                     end
              context.dashboard_url(path)
            end
          else
            fields[:_hidden_fields]["images"] = { "_hidden" => true, "reason" => "not_authorized" }
          end
        end
        fields
      when StripeCard
        fields = { event: visible_summary(record.event, context:), created_at: record.created_at,
                   _hidden_fields: association_markers(context, event: record.event, cardholder: record.user, card_grant: record.card_grant)
}
        fields[:user_id] = record.stripe_cardholder.user_id
        fields[:card_grant_id] = record.card_grant&.id
        fields[:cardholder] = visible_summary(record.user, context:)
        fields[:card_grant] = visible_summary(record.card_grant, context:)
        if context.authz.allowed_to?(:edit?, record)
          fields[:name] = record.name
        else
          fields[:_hidden_fields].merge!(policy_markers(name: false))
        end
        if context.staff_read?
          month = record.stripe_exp_month
          year = record.stripe_exp_year
          fields.merge!(exp_month: month, exp_year: year, expiry: (format("%02d/%d", month, year) if month && year),
                        card_type: record.card_type, network: "Visa", spending_limit: { amount_cents: record.balance_available, currency: "USD" },
                        lifetime_spend_cents: record.total_spent)
        end
        fields
      when Invoice, Event::Application, Receipt, Contract, Tax::Form
        actor = record.try(:creator) || record.try(:user)
        event = Records.event_for(record)
        fields = { event: visible_summary(event, context:), creator: visible_summary(actor, context:),
                   _hidden_fields: association_markers(context, event:, creator: actor)
}
        case record
        when Invoice then fields.merge!(invoice_detail(record, context:))
        when Event::Application
          fields.merge!(accessibility_notes: record.accessibility_notes, annual_budget_cents: record.annual_budget_cents,
                        committed_amount_cents: record.committed_amount_cents, team_size: record.team_size, funding_source: record.funding_source,
                        website_url: record.website_url, political_involvement: record.political_description.present?,
                        political_description: record.political_description, previously_applied: record.previously_applied,
                        planning_duration: record.planning_duration, affiliations: record.affiliations.map(&:to_s), referrer: record.referrer,
                        teen_led: record.teen_led?, approved_at: record.approved_at, rejected_at: record.rejected_at, archived_at: record.archived_at,
                        status_label: record.archived? ? "Archived" : record.aasm_state.humanize)
          if context.authz.allowed_to?(:view_admin_tools?, :staff)
            fields.merge!(referral_code: record.referral_code, airtable_synced_at: record.airtable_synced_at,
                          airtable_record_id: record.airtable_record_id, airtable_status: record.airtable_status,
                          airtable_sync_status: record.airtable_synced_at? ? "Synced" : "Not synced", contract_status: contract_status(record.contract))
          end
        when Receipt
          fields.merge!(suggested_memo: record.suggested_memo, upload_method: record.upload_method,
                        data_extracted: record.data_extracted?, attachment_size_bytes: record.file.blob&.byte_size)
        when Contract
          fields.merge!(comments: comments(record, context:), agreement_name: record.agreement_name, void_at: record.void_at)
        when Tax::Form
          fields.merge!(sent_at: record.sent_at, source: record.source)
        end
        fields
      when Announcement
        { body: record.render }
      when Document, RecurringDonation, GSuite
        {}
      end
    end

    def invoice_detail(record, context:)
      item, code = ledger_panel_sources(record.hcb_code, record.ledger_item, context:)
      {
        item_description: record.item_description, due_date: record.due_date, status_label: record.state_text,
        sponsor_name: record.sponsor&.name, item_amount_cents: record.item_amount,
        amount_paid_cents: record.amount_paid, sent_at: record.created_at, archived_at: record.archived_at,
        voided_at: record.void_v2_at, manually_marked_as_paid_at: record.manually_marked_as_paid_at,
        manually_marked_as_paid_by: visible_summary(record.manually_marked_as_paid_user, context:),
      }.merge(ledger_panel(record.hcb_code, item, code, context:)).tap { |fields| fields[:receipt_count] ||= 0 }
    end

    def reimbursement_timeline(report, context:)
      versions = report.versions.to_a
      first_submitted_at = versions.filter_map do |version|
        version.created_at if version.changeset["aasm_state"]&.second == "submitted"
      end.min
      entries = versions.filter_map do |version|
        state = version.changeset["aasm_state"]&.second
        unless state
          changed_fields = version.changeset.excluding("updated_at", "conversion_rate", "legal_entity_payout_method_id")
                                  .select { |_, changes| changes.any?(&:present?) }.keys
          next if changed_fields.empty?

          next({ type: "report_change", event: version.event, changed_fields:, created_at: version.created_at })
        end
        next if state == "reimbursement_requested" && version.whodunnit == report.user_id.to_s && !report.team_review_required?

        { type: "report_state", state:, created_at: version.created_at }
      end
      if first_submitted_at
        report.expenses.with_deleted.includes(:versions).find_each do |expense|
          expense.versions.each do |version|
            next if version.event == "destroy" || version.created_at < first_submitted_at

            version.association(:item).target = expense
            next unless (version.changeset["reimbursement_report_id"]&.second || version.object&.dig("reimbursement_report_id")) == report.id

            entries << {
              type: "expense_change", event: version.event, deleted: expense.deleted?, created_at: version.created_at,
              expense_id: (expense.id unless expense.deleted?),
            }
          end
        end
      end
      visible = report.comments.includes(:user).select { |comment| context.authz.allowed_to?(:show?, comment) }
      entries.concat(format_comments(visible, comment_audit_actions(visible), context:).map { |comment| comment.merge(type: "comment") })
      entries.sort_by { |entry| entry.fetch(:created_at) }
    end

    def payout_timeline(report, context:)
      holding = report.payout_holding
      item = payout_ledger_item(holding, context:)
      report.versions.where_object_changes_to(aasm_state: "reimbursed").reorder(created_at: :desc, id: :desc).limit(10).map do |version|
        {
          event: "reimbursed", created_at: version.created_at, verb: report.initiated_transfer_text,
          transfer_type: report.transfer_text, amount_cents: holding&.amount_cents,
          recipient: visible_summary(report.user, context:), ledger_item: (ledger_summary(item, context:) if item),
        }
      end
    end

    def payout_ledger_item(holding, context:)
      transfer = holding&.payout_transfer
      visible_ledger_item(transfer.ledger_item, context:) if transfer && context.record_in_scope?(transfer)
    end

    def contract_status(contract)
      return unless contract
      return "Signed by all parties" if contract.signed?

      parties = contract.parties.not_hcb
      return "Ready for HCB signature" if parties.all?(&:signed?)

      "Waiting on #{parties.pending.map(&:role).to_sentence}"
    end

    def transfer_detail(record, context:)
      item, code = ledger_panel_sources(record.hcb_code, record.ledger_item, context:)
      requester = record.is_a?(CheckDeposit) ? record.created_by : record.user
      transfer_history(record, item, code, context:).merge(
        event: event_activity(record.event, context:), created_at: record.created_at, requested_by: visible_summary(requester, context:),
        comments: serialize_comments(Comment.where(commentable: [record, item, code].compact), context:),
        tags: tags(item || code, context:), counterparty_history: counterparty_history(record, context:),
        _hidden_fields: association_markers(context, event: record.event, requested_by: requester, sender: requester)
      )
    end

    def counterparty_history(record, context:)
      name = record.try(:recipient_name).to_s.strip
      return { records: [], unavailable_reason: "No counterparty name is recorded for this transfer" } if name.empty?

      types = [AchTransfer, Wire, WiseTransfer, PaypalTransfer]
      matches = types.flat_map do |type|
        relation = type.where("lower(btrim(recipient_name)) = lower(?)", name)
        if context.connection.scoped_records.present?
          relation = relation.where(event_id: context.connection.scoped_records.fetch("event_ids", []))
        end
        relation = relation.where.not(id: record.id) if type == record.class
        relation.find_each(cursor: %i[created_at id], order: %i[desc desc], batch_size: 100)
                .lazy.select { |transfer| Records.readable?(transfer, context:) }.first(10)
      end
      recent = matches.sort_by { |transfer| [-transfer.created_at.to_f, -transfer.id, transfer.class.name] }.first(10)
      { records: recent.map { |transfer| serialize_summary(transfer, context:) }, matched_by: "recipient_name" }
    end

    def transfer_history(record, item, code, context:)
      pending = item&.canonical_pending_transactions || code&.canonical_pending_transactions
      ledger_panel(record.hcb_code, item, code, context:).merge(
        history: {
          pending_transactions: (pending&.reorder(date: :desc, id: :desc)&.limit(10) || []).map do |transaction|
            {
              id: transaction.id, date: transaction.date, memo: transaction.smart_memo, amount_cents: transaction.amount_cents,
              settled: transaction.settled?, declined: transaction.declined?,
            }
          end,
          versions: context.staff_read? ? version_history(record) : [],
        },
      )
    end

    def ledger_panel_sources(hcb_code, item, context:, expansion: nil)
      code = expansion ? expansion.ledger_codes[hcb_code] : HcbCode.find_by(hcb_code:) if hcb_code.present?
      [visible_ledger_item(item || code&.ledger_item, context:), (code if code && context.authz.allowed_to?(:show?, code))]
    end

    def visible_ledger_item(item, context:)
      item if item && Records.readable?(item, context:)
    end

    def ledger_panel(hcb_code, item, code, context:)
      receipts = item&.receipts || code&.receipts
      {
        hcb_code:, ledger_item: (ledger_summary(item, context:) if item),
        receipts: (receipts&.reorder(created_at: :desc, id: :desc)&.limit(10) || []).filter_map { |receipt| visible_summary(receipt, context:) },
        receipt_required: item&.receipt_required?, receipt_count: item&.receipt_count,
      }
    end

    def ledger_summary(item, context:)
      routes = Rails.application.routes.url_helpers
      {
        record_type: "ledger_item", id: item.id, url: context.dashboard_url(routes.ledger_item_path(item)), status: item.status,
        date: item.datetime.to_date, memo: item.memo, amount_cents: item.amount_cents, linked_object_type: item.linked_object_type,
      }
    end

    def card_charge_chart_fields(item, context:, hidden:)
      charge = item.linked_object
      return {} unless charge.is_a?(CardCharge)

      card = charge.stripe_card
      unless item.author_id == context.effective_user.id || (card && context.authz.allowed_to?(:view_merchant_details?, card))
        hidden.merge!(policy_markers(merchant_name: false, category: false))
        return {}
      end

      {
        merchant_name: (YellowPages::Merchant.lookup(network_id: charge.merchant_network_id).name if charge.merchant_network_id.present?) || charge.stripe_merchant_name,
        category: BreakdownEngine::Categorizer.new(charge.merchant_category).run,
      }
    end

    def event_detail(event, context:)
      transactions = event.canonical_transactions.reorder(date: :desc, id: :desc)
      activity = visible_records(transactions, context:)
      pending_disbursements = Disbursement.pending.or(Disbursement.reviewing)
      pending_disbursements = pending_disbursements.where(event:).or(pending_disbursements.where(source_event: event))
      pending_reimbursements = visible_records(event.reimbursement_reports.pending, context:)
      grants = visible_records(event.card_grants.order(created_at: :desc, id: :desc), context:)
      disbursements = visible_records(pending_disbursements.order(id: :desc), context:)
      financial_counts = {
        pending_reimbursement_count: pending_reimbursements.size,
        card_grants_count: grants.size,
      }
      organizers = if context.authz.allowed_to?(:view_as_team?, event)
                     event.organizer_positions.includes(:user, organizer_position_invite: :sender).filter_map do |position|
                       summary = visible_summary(position.user, context:)
                       invite = position.organizer_position_invite
                       summary&.merge(organization_role: position.role, invited_at: invite&.created_at,
                                      invited_by: visible_summary(invite&.sender, context:))
                     end
                   else
                     []
                   end
      pending_items = Ledger::Query.new(SetLedgerFilters::VISIBLE).execute(ledgers: [event.ledger])
                                   .where(status: :pending, linked_object_type: %w[AchTransfer Wire Check IncreaseCheck CheckDeposit WiseTransfer PaypalTransfer])
                                   .select { |item| context.allowed_to_read?(item) }
      missing_ach = visible_records(event.ach_transfers.pending, context:).reject do |transfer|
        pending_items.any? { |item| item.linked_object_type == "AchTransfer" && item.linked_object_id == transfer.id }
      end
      financial_counts[:pending_transfer_count] = pending_items.size + disbursements.size + missing_ach.size
      pending_transfers = pending_items.first(10).map { |item| ledger_summary(item, context:) }
      pending_transfers.concat((disbursements + missing_ach).first(10 - pending_transfers.size).map { |record| serialize_summary(record, context:) })
      flow = if context.authz.allowed_to?(:view_income_and_expenses?, event)
               BreakdownEngine::MoneyFlow.new(event).run.slice(:money_in_cents, :money_out_cents)
             else
               {}
             end
      staff_details = context.authz.allowed_to?(:view_admin_tools?, :staff)
      financials_visible = context.authz.allowed_to?(:view_income_and_expenses?, event)
      available_balance_visible = context.authz.allowed_to?(:async_balance?, event)
      contractor_reviews_visible = context.authz.allowed_to?(:review?, event, with: Payroll::PositionPolicy)
      if financials_visible
        financial_counts.merge!(total_revenue_cents: event.ledger.revenue_cents, total_expenses_cents: event.ledger.expenses_cents)
      end
      if staff_details
        financial_counts[:total_raised_cents] = event.total_raised.to_i
        financial_counts[:fee_waiver_applied] = (event.fee_waiver_applied if event.has_attribute?(:fee_waiver_applied))
      end
      financial_counts[:available_balance_cents] = event.balance_available_v2_cents if available_balance_visible
      financial_counts[:contractors_pending_review_count] = event.payroll_invoices.submitted.count if contractor_reviews_visible
      financial_counts.merge(
        _hidden_fields: policy_markers(event_groups: context.authz.allowed_to?(:view_as_team?, event),
                                       affiliations: context.authz.allowed_to?(:view_as_team?, event),
                                       balance_history_summary: context.authz.allowed_to?(:balance_by_date?, event),
                                       change_history: context.authz.allowed_to?(:audit_log?, event),
                                       service_level: staff_details, fee_waiver_applied: staff_details,
                                       total_raised_cents: staff_details, available_balance_cents: available_balance_visible,
                                       total_revenue_cents: financials_visible, total_expenses_cents: financials_visible,
                                       contractors_pending_review_count: contractor_reviews_visible),
        card_grants: grants.first(10).map { |grant| serialize_summary(grant, context:) },
        stripe_cards: event.stripe_cards.order(created_at: :desc, id: :desc).each.lazy.filter_map { |card| visible_summary(card, context:) }.first(10),
        event_groups: (Event::Group.joins(:memberships).where(event_group_memberships: { event_id: event.id }).order(:id).map { |group| { id: group.id, name: group.name } } if context.authz.allowed_to?(:view_as_team?, event)),
        affiliations: (event.affiliations.map(&:to_s) if context.authz.allowed_to?(:view_as_team?, event)),
        organizers:, recent_transactions: activity.first(10).map { |record| serialize_summary(record, context:) },
        recent_activity: activity.first(5).map { |record| serialize_summary(record, context:) },
        recent_transactions_total_count: activity.size, tags: tags(event, context:), comments: comments(event, context:),
        balance_history_summary: balance_history(event, context:),
        change_history: (version_history(event) if context.authz.allowed_to?(:audit_log?, event)),
        pending_transfers:, pending_transfers_truncated: financial_counts[:pending_transfer_count] > pending_transfers.size,
        sub_organizations: event.visible_subevents(context.effective_user).order(:id).filter_map { |child| visible_summary(child, context:) },
        transactions_past_year_count: BreakdownEngine::Heatmap.new(event).run.fetch(:transactions_count),
        pending_reimbursements: pending_reimbursements.first(10).map { |record| serialize_summary(record, context:) },
        service_level: (event.service_level if staff_details)
      ).merge(flow)
    end

    def user_detail(user, context:)
      grants = visible_records(user.card_grants.order(id: :desc), context:)
      reports = visible_records(user.reimbursement_reports.order(created_at: :desc, id: :desc), context:)
      staff_details = context.authz.allowed_to?(:admin_details?, user)
      invoice_details = context.authz.allowed_to?(:admin_details_invoices?, user)
      hidden = policy_markers(audit_history: staff_details, transfer_limit: staff_details, invoices: invoice_details)
      hidden.merge!(association_markers(context, locked_by: user.locked_by)) if staff_details && user.locked?
      fields = {
        organizations: user.organizer_positions.includes(:event).filter_map do |position|
          visible_summary(position.event, context:)&.merge(role: position.role)
        end,
        stripe_cards: user.stripe_cards.includes(:card_grant).order(created_at: :desc, id: :desc).filter_map do |card|
          visible_summary(card, context:) unless card.card_grant
        end,
        event_applications: user.applications.filter_map { |application| visible_summary(application, context:) },
        created_at: user.created_at, last_activity_at: user.last_seen_at,
        recent_activities: recent_user_activities(user, context:),
        card_grants_count: grants.size, reimbursement_reports_count: reports.size,
        card_grant_links: record_links(grants, context:),
        reimbursement_report_links: record_links(reports, context:) { |report| { name: report.name } },
        card_locking: { locked: user.cards_locked?, suppressed_until: user.card_locking_suppressed_until },
        _hidden_fields: hidden,
        audit_history: (version_history(user) if staff_details),
        transfer_limit: (Governance::Admin::Transfer::Limit.find_by(user_id: user.id)&.amount_cents if staff_details),
      }
      if staff_details
        fields.merge!(public_id: user.public_id, locked: user.locked?, locked_at: user.locked_at,
                      locked_by: (visible_summary(user.locked_by, context:) if user.locked?))
      end
      fields[:invoices] = user_invoices(user, context:) if invoice_details
      fields.merge!(user_dashboard_sections(user, context:))
      fields.merge!(user_settings_fields(user, context:))
      if context.authz.allowed_to?(:change_admin_settings?, user)
        fields.merge!(running_balance_enabled: user.running_balance_enabled?, phone_number_verification_bypassed: user.phone_number_verification_bypassed?)
      end
      fields
    end

    def user_dashboard_sections(user, context:)
      fields = {}
      if context.authz.allowed_to?(:admin_details_emburse_cards?, user)
        cards = user.emburse_cards.order(created_at: :desc, id: :desc)
        fields[:emburse_cards] = cards.each.lazy.select { |card| context.allowed_to_read?(card) }.first(10).map do |card|
          { id: card.id, last4: card.last_four }
        end
      end
      if context.authz.allowed_to?(:admin_details_payments?, user)
        payments = user.payments_received.includes(:event).order(created_at: :desc, id: :desc)
        fields[:payments_received] = payments.each.lazy.select { |payment| context.allowed_to_read?(payment) }.first(10).map do |payment|
          { id: payment.id, purpose: payment.purpose, amount_cents: payment.amount_cents, status_label: payment.state_text }
        end
      end
      fields
    end

    def user_settings_fields(user, context:)
      fields = {}
      if context.authz.allowed_to?(:edit_featurepreviews?, user)
        fields[:feature_previews] = { sudo_mode_2015_07_21: Flipper.enabled?(:sudo_mode_2015_07_21) || Flipper.enabled?(:sudo_mode_2015_07_21, user) }
      end
      fields[:discord_linked] = user.has_discord_account? if context.authz.allowed_to?(:edit_integrations?, user)
      fields[:comment_notifications] = user.comment_notifications if context.authz.allowed_to?(:edit_notifications?, user)
      fields[:session_validity_preference] = user.session_validity_preference if context.authz.allowed_to?(:edit_security?, user)
      if context.authz.allowed_to?(:edit_payout?, user)
        methods = user.personal_legal_entity&.payout_methods&.unarchived
        fields[:payout_methods] = methods&.includes(:details)&.order(:id)&.limit(10).to_a.map do |method|
          { id: method.id, name: method.display_name }
        end
      end
      fields
    end

    def user_invoices(user, context:)
      invoices = user.invoices.includes(:sponsor).order(created_at: :desc, id: :desc)
      if context.connection.scoped_records.present?
        invoices = invoices.where(sponsor_id: Sponsor.where(event_id: context.connection.scoped_records.fetch("event_ids", [])).select(:id))
      end
      invoices.limit(10).filter_map do |invoice|
        if Records.readable?(invoice, context:)
          { id: invoice.id, amount_cents: invoice.total, status_label: invoice.state_text }
        end
      end
    end

    def recent_user_activities(user, context:)
      PublicActivity::Activity.where(owner: user).where(trackable_type: Records::TYPES.values.map { |model,| model.base_class.name }.uniq)
                              .order(created_at: :desc, id: :desc).limit(50).includes(:trackable).filter_map do |activity|
        record = activity.trackable
        next unless record && Records::TYPES.values.any? { |model,| record.is_a?(model) } && Records.readable?(record, context:)

        { action: activity.key, created_at: activity.created_at, record_type: Records.type_for(record), id: record.id,
          url: context.dashboard_url(Records.dashboard_path(record, context:))
}
      end.first(10)
    end

    def card_grant_detail(record, context:)
      card = record.stripe_card
      transactions = card ? recent_activity(card.canonical_transactions, context:) : []
      stripe_card = if card && context.authz.allowed_to?(:show?, card)
                      frozen_at = card.activities.where(key: "stripe_card.frozen").maximum(:created_at) if card.frozen?
                      {
                        id: card.id, status: card.stripe_status, frozen: card.frozen?, last_frozen_at: frozen_at,
                        last_frozen_by: visible_summary(card.last_frozen_by, context:),
                        last4: card.last4, exp_month: card.stripe_exp_month, exp_year: card.stripe_exp_year,
                        expiry: (format("%02d/%d", card.stripe_exp_month, card.stripe_exp_year) if card.stripe_exp_month && card.stripe_exp_year),
                      }
                    end
      {
        event: visible_summary(record.event, context:), sender: visible_summary(record.sent_by, context:),
        recipient: visible_summary(record.user, context:), comments: comments(record, context:), tags: tags(record.disbursement&.ledger_item, context:),
        _hidden_fields: association_markers(context, event: record.event, sender: record.sent_by, recipient: record.user,
                                                    unspent_funds_policy: record.event),
        instructions: record.instructions, expires_at: record.expiration_at, recent_transactions: transactions, stripe_card:,
        created_at: record.created_at, status_label: record.state_text,
        remaining_balance_cents: record.balance_cents,
        unspent_funds_policy: ("Return to #{record.event.name}" if Records.readable?(record.event, context:)),
        spending_controls: {
          allowed_merchants: record.allowed_merchants, disallowed_merchants: record.disallowed_merchants,
          allowed_categories: record.allowed_categories, disallowed_categories: record.disallowed_categories,
          keyword_lock: record.keyword_lock, one_time_use: record.one_time_use, pre_authorization_required: record.pre_authorization_required,
          limit_cents: card&.spending_limit_amount, limit_interval: card&.spending_limit_interval,
        },
      }
    end

    def expand_disbursements(records, context:)
      events = visible_records(records.flat_map { |record| [record.source_event, record.event] }.compact.uniq, context:)
      event_summaries = events.to_h { |event| [event.id, serialize_summary(event, context:)] }
      visible_pairs = records.select { |record| event_summaries.key?(record.source_event_id) && event_summaries.key?(record.event_id) }
      sides_by_id = records.to_h do |record|
        [record.id, disbursement_hcb_codes(record, event_summaries).values]
      end
      codes = HcbCode.where(hcb_code: sides_by_id.values.flatten).includes(:ledger_item).index_by(&:hcb_code)
      sources = records.to_h do |record|
        sides = sides_by_id.fetch(record.id).filter_map do |hcb_code|
          code = codes[hcb_code]
          visible_ledger_item(code&.ledger_item, context:) || (code if code && context.authz.allowed_to?(:show?, code))
        end
        [record.id, [record, *sides]]
      end
      threads = Comment.where(commentable: sources.values.flatten.uniq).includes(:user).order(created_at: :desc, id: :desc)
      grouped = threads.group_by { |comment| [comment.commentable_type, comment.commentable_id] }
      comments_by_id = sources.transform_values do |sides|
        comments = sides.flat_map { |side| grouped.fetch([side.class.polymorphic_name, side.id], []) }.uniq
        visible_comments(comments.sort_by { |comment| [-comment.created_at.to_f, -comment.id] }, context:)
      end
      audit_actions = comment_audit_actions(comments_by_id.values.flatten.uniq)
      DisbursementExpansion.new(
        histories: disbursement_histories(visible_pairs, context:),
        event_summaries:,
        recent_transactions: expanded_recent_transactions(event_summaries.keys, context:),
        ledger_codes: codes,
        comments: comments_by_id.transform_values { |comments| format_comments(comments, audit_actions, context:) }
      )
    end

    def disbursement_hcb_codes(record, event_summaries)
      {
        outgoing: (record.outgoing_hcb_code if event_summaries[record.source_event_id]),
        incoming: (record.incoming_hcb_code if event_summaries[record.event_id]),
      }.compact
    end

    def expanded_recent_transactions(event_ids, context:)
      return {} if event_ids.empty?

      ranked = CanonicalEventMapping.on_main_ledger.where(event_id: event_ids).joins(:canonical_transaction).select(
        :event_id, :canonical_transaction_id,
        Arel.sql("ROW_NUMBER() OVER (PARTITION BY event_id ORDER BY canonical_transactions.date DESC, canonical_transactions.id DESC) AS recent_rank")
      )
      ids_by_event = CanonicalEventMapping.from(ranked, :recent).where("recent_rank <= 5").order(Arel.sql("recent_rank"))
                                          .pluck(Arel.sql("recent.event_id"), Arel.sql("recent.canonical_transaction_id")).group_by(&:first)
      transactions = CanonicalTransaction.where(id: ids_by_event.values.flatten(1).map(&:last)).includes(:event).index_by(&:id)
      ids_by_event.transform_values do |entries|
        entries.filter_map { |_, id| visible_summary(transactions[id], context:) }
      end
    end

    def disbursement_histories(records, context:)
      pairs = records.map { |record| disbursement_pair(record) }.uniq
      relation = pairs.reduce(Disbursement.none) do |scope, (source_id, destination_id)|
        scope.or(Disbursement.where(source_event_id: source_id, event_id: destination_id))
             .or(Disbursement.where(source_event_id: destination_id, event_id: source_id))
      end
      relation.includes(:event, :source_event, :requested_by).order(created_at: :desc, id: :desc)
              .select { |record| Records.readable?(record, context:) }.group_by { |record| disbursement_pair(record) }
    end

    def disbursement_pair(record)
      [record.source_event_id, record.event_id].sort_by(&:to_i)
    end

    def disbursement_detail(record, context:, expansion: nil)
      source = event_activity(record.source_event, context:, expansion:)
      destination = event_activity(record.event, context:, expansion:)
      history = if source && destination
                  histories = expansion&.histories || disbursement_histories([record], context:)
                  histories.fetch(disbursement_pair(record), []).reject { |transfer| transfer.id == record.id }
                else
                  []
                end

      sides = [record]
      side_details = { outgoing: (record.outgoing_hcb_code if source), incoming: (record.incoming_hcb_code if destination) }.filter_map do |direction, hcb_code|
        next unless hcb_code

        item, code = ledger_panel_sources(hcb_code, nil, context:, expansion:)
        sides << (item || code) if item || code
        ledger_panel(hcb_code, item, code, context:).merge(direction:)
      end
      {
        source_event: source, destination_event: destination,
        transfer_history: history.first(10).map { |transfer| serialize_summary(transfer, context:, expansion:) },
        pair_history_total: history.size, pair_history_truncated: history.size > 10,
        how_to_get_rest: ("Page through list_records with record_type: disbursement and event_id: #{source[:id]}; keep transfers with the other organization ID #{destination[:id]} in either direction, excluding transfer #{record.id}." if history.size > 10),
        requested_by: visible_summary(record.requested_by, context:), fulfilled_by: visible_summary(record.fulfilled_by, context:),
        _hidden_fields: association_markers(context, requested_by: record.requested_by, fulfilled_by: record.fulfilled_by),
        status_label: record.state_text, scheduled_on: record.scheduled_on, transfer_sides: side_details,
        comments: expansion ? expansion.comments.fetch(record.id) : serialize_comments(Comment.where(commentable: sides), context:),
      }
    end

    def event_summary(event, context:, expansion:)
      expansion ? expansion.event_summaries[event&.id] : visible_summary(event, context:)
    end

    def event_activity(event, context:, expansion: nil)
      summary = event_summary(event, context:, expansion:)
      return unless summary

      activity = expansion ? expansion.recent_transactions.fetch(event.id, []) : recent_activity(event.canonical_transactions, context:)
      summary.merge(
        recent_activity: activity,
        _untrusted_content_fields: summary[:_untrusted_content_fields] | ["recent_activity"]
      )
    end

    def recent_activity(transactions, context:)
      transactions.reorder(date: :desc, id: :desc).each.lazy.filter_map { |transaction| visible_summary(transaction, context:) }.first(5)
    end

    def record_links(records, context:)
      records.first(10).map do |record|
        link = { id: record.id, url: context.dashboard_url(Records.dashboard_path(record, context:)) }
        block_given? ? link.merge(yield(record)) : link
      end
    end

    def balance_history(event, context:)
      return unless context.authz.allowed_to?(:balance_by_date?, event)

      today = Date.current
      {
        current: { date: today, balance_cents: event.balance_v2_cents },
        previous: { date: today - 30, balance_cents: event.balance_v2_cents(end_date: today - 30) },
      }
    end

    def version_history(record)
      record.versions.reorder(created_at: :desc, id: :desc).limit(10).map do |version|
        entry = { id: version.id, event: version.event, created_at: version.created_at }
        if record.is_a?(Event) && version.event == "update"
          names = version.changeset["name"]
          entry[:changes] = { name: names } if names&.any?(&:present?)
        end
        entry
      end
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

    def hidden_marker(reason)
      { "_hidden" => true, "reason" => reason }
    end

    def association_markers(context, **associations)
      associations.each_with_object({}) do |(field, record), markers|
        next if !record || Records.readable?(record, context:)

        markers[field.to_s] = hidden_marker(context.record_in_scope?(record) ? "not_authorized" : "out_of_scope")
      end
    end

    def visible_records(relation, context:)
      relation.select { |record| Records.readable?(record, context:) }
    end

    def comments(record, context:)
      return [] unless record.respond_to?(:all_comments)

      serialize_comments(record.all_comments, context:)
    end

    def serialize_comments(threads, context:)
      visible = visible_comments(threads.includes(:user).reorder(created_at: :desc, id: :desc), context:)
      format_comments(visible, comment_audit_actions(visible), context:)
    end

    def visible_comments(threads, context:)
      threads.lazy.select { |comment| context.authz.allowed_to?(:show?, comment) }.first(10)
    end

    def comment_audit_actions(visible)
      logs = AuditLog.where(target_type: "Comment", target_id: visible.map(&:id), undone_at: nil)
      logs.pluck(:target_id, :action_name).group_by(&:first)
    end

    def format_comments(visible, audit_actions, context:)
      visible.map do |comment|
        actions = audit_actions.fetch(comment.id, []).map(&:last)
        {
          id: comment.id, content: comment.content, admin_only: comment.admin_only?, created_at: comment.created_at,
          author: ({ id: comment.user.id, name: comment.user.name } if comment.user && context.record_in_scope?(comment.user)),
          _hidden_fields: association_markers(context, author: comment.user),
          added_by_mcp: actions.intersect?(%w[add_internal_comment add_internal_note add_contract_comment]),
          edited_by_mcp: actions.include?("update_internal_comment"),
        }
      end
    end

    def tags(record, context:)
      item = record.is_a?(Ledger::Item) ? record : record.try(:ledger_item)
      tag_source = record.respond_to?(:tags) ? record : item
      return [] unless tag_source

      added_at = if item
                   AuditLog.where(action_name: "add_tag", target_type: "Ledger::Item", target_id: item.id, undone_at: nil)
                           .pluck(:after_state).group_by { |state| state["tag_id"] }
                 else
                   {}
                 end
      tagged_at = item ? item.ledger_item_tags.pluck(:tag_id, :created_at).to_h : {}
      tag_source.tags.select { |tag| context.allowed_to_read?(tag) }.map do |tag|
        by_mcp = added_at.fetch(tag.id, []).any? { |state| state["tagged_at"] == tagged_at[tag.id]&.iso8601(6) }
        { id: tag.id, label: tag.label, added_by_mcp: by_mcp }
      end
    end

  end
end
