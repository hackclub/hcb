# frozen_string_literal: true

module AdminMcp
  module Records
    TYPES = {
      "event"                 => [Event, %i[name description], :aasm_state, :event_path],
      "ach_transfer"          => [AchTransfer, %i[payment_for recipient_name], :aasm_state, :ach_transfer_path],
      "disbursement"          => [Disbursement, %i[name], :aasm_state, :disbursement_path],
      "canonical_transaction" => [CanonicalTransaction, %i[memo custom_memo friendly_memo], nil, :canonical_transaction_path],
      "card_grant"            => [CardGrant, %i[purpose], :status, :card_grant_path],
      "reimbursement_report"  => [Reimbursement::Report, %i[name], :aasm_state, :reimbursement_report_path],
      "donation"              => [Donation, %i[message], :aasm_state, :donation_path],
      "user"                  => [User, %i[full_name preferred_name], :access_level, :user_path],
      "invoice"               => [Invoice, %i[memo], :status, :invoice_path],
      "event_application"     => [Event::Application, %i[name description], :aasm_state, :application_path],
      "receipt"               => [Receipt, %i[extracted_merchant_name suggested_memo], nil, nil],
      "ledger_item"           => [Ledger::Item, %i[memo], :status, :ledger_item_path],
      "contract"              => [Contract, %i[type], :aasm_state, nil],
      "check"                 => [Check, %i[memo payment_for], :aasm_state, :check_path],
      "increase_check"        => [IncreaseCheck, %i[memo payment_for], :aasm_state, :increase_check_process_admin_path],
      "wire"                  => [Wire, %i[memo payment_for], :aasm_state, :wire_path],
      "wise_transfer"         => [WiseTransfer, %i[payment_for], :aasm_state, :wise_transfer_process_admin_path],
      "paypal_transfer"       => [PaypalTransfer, %i[memo payment_for], :aasm_state, :paypal_transfer_process_admin_path],
      "check_deposit"         => [CheckDeposit, [], :increase_status, :admin_check_deposit_path],
      "stripe_card"           => [StripeCard, [], :stripe_status, :stripe_card_path],
      "tax_form"              => [Tax::Form, %i[form_type entity_type], :aasm_state, :tax_form_path],
      "announcement"          => [Announcement, %i[title], :aasm_state, :announcement_path],
      "document"              => [Document, %i[name], :aasm_state, :document_path],
      "recurring_donation"    => [RecurringDonation, [], :stripe_status, nil],
      "g_suite"               => [GSuite, %i[domain], :aasm_state, nil],
    }.freeze

    module_function

    def definition(type)
      TYPES.fetch(type) { raise ArgumentError, "Unknown record type" }
    end

    def type_for(record)
      TYPES.find { |_, (model, *)| record.is_a?(model) }&.first || raise(ArgumentError, "Unknown record type")
    end

    def find!(type, id)
      model = definition(type).first
      id = id.to_s
      return model.find(id) if id.match?(/\A[0-9]+\z/)

      public_record = model.find_by_public_id(id) if model.respond_to?(:find_by_public_id)
      public_record || (model.friendly.find(id) if model.in?([Event, User])) || raise(ActiveRecord::RecordNotFound)
    end

    def readable?(record, context:)
      return false unless context.record_in_scope?(record)

      case record
      when Receipt
        item = record.receiptable
        event = event_for(item)
        context.staff_read? || record.user_id == context.effective_user.id ||
          (item.is_a?(Ledger::Item) && event && context.authz.allowed_to?(:view_as_team?, event) && context.authz.allowed_to?(:show?, item))
      when Contract then context.staff_read? || contract_party(record, context:).present?
      when Announcement
        context.authz.allowed_to?(:show?, record.event) && context.authz.allowed_to?(:show?, record)
      when Document
        context.authz.allowed_to?(:show?, record) || (!record.archived? && context.authz.allowed_to?(:download?, record))
      when RecurringDonation
        context.staff_read? || context.authz.allowed_to?(:view_as_team?, record.event)
      when Wire, IncreaseCheck, WiseTransfer, PaypalTransfer
        context.authz.allowed_to?(:view_processing_tools?, record) || transfer_dashboard_visible?(record, context:)
      when User
        context.authz.allowed_to?(:show?, record) || teammate?(record, context:)
      when AchTransfer, Check, Disbursement
        context.authz.allowed_to?(:show?, record) ||
          [event_for(record), (record.source_event if record.is_a?(Disbursement))].compact.any? do |event|
            context.record_in_scope?(event) && context.authz.allowed_to?(:view_as_team?, event)
          end
      else context.authz.allowed_to?(:show?, record)
      end
    end

    def transfer_dashboard_visible?(record, context:)
      event = record.event
      event && context.authz.allowed_to?(:view_as_team?, event) &&
        record.ledger_item && context.allowed_to_read?(record.ledger_item)
    end

    def teammate?(record, context:)
      record.organizer_positions.includes(:event).any? do |position|
        position.event.present? && context.record_in_scope?(position.event) && context.authz.allowed_to?(:view_as_team?, position.event)
      end
    end

    def contract_party(record, context:)
      record.parties.find { |party| party.user_id.present? && context.authz.allowed_to?(:show?, party) }
    end

    def event_for(record)
      case record
      when Receipt then event_for(record.receiptable)
      when Ledger::Item then record.primary_ledger&.event || record.primary_ledger&.card_grant&.event
      when Tax::Form then record.legal_entity.managing_event
      else record.try(:event)
      end
    end

    def dashboard_path(record, context:)
      routes = Rails.application.routes.url_helpers
      case record
      when Invoice
        routes.invoice_path(record.slug.presence || record.id)
      when Receipt
        if context.staff_read?
          routes.receipts_admin_index_path(user_id: record.user_id)
        elsif record.user_id == context.effective_user.id
          routes.my_inbox_path
        else
          routes.ledger_item_path(record.receiptable)
        end
      when Wire, IncreaseCheck, WiseTransfer, PaypalTransfer
        if context.authz.allowed_to?(:view_processing_tools?, record)
          routes.public_send(definition(type_for(record)).last, record)
        else
          routes.ledger_item_path(record.ledger_item)
        end
      when Contract
        party = contract_party(record, context:)
        party ? routes.contract_party_path(party) : routes.contracts_admin_index_path
      when CheckDeposit
        if context.staff_read?
          routes.admin_check_deposit_path(record)
        elsif record.ledger_item && context.allowed_to_read?(record.ledger_item)
          routes.ledger_item_path(record.ledger_item)
        else
          routes.event_check_deposits_path(record.event)
        end
      when Document
        context.authz.allowed_to?(:show?, record) ? routes.document_path(record) : routes.document_download_path(record)
      when RecurringDonation
        context.staff_read? ? routes.recurring_donations_admin_index_path(recurring_donation_id: record.id) : routes.event_donation_overview_path(record.event)
      when GSuite
        context.staff_read? ? routes.google_workspace_process_admin_path(record) : routes.event_g_suite_overview_path(record.event)
      else
        routes.public_send(definition(type_for(record)).last, record)
      end
    end

    def relation(type, query:, event_id:, status:, context:)
      model, query_fields, status_field, = definition(type)
      records = model.all
      if event_id
        event = find!("event", event_id)
        records = case type
                  when "event" then records.where(id: event.id)
                  when "canonical_transaction" then event.canonical_transactions
                  when "user" then records.where(id: event.users.select(:id))
                  when "disbursement" then records.where(event:).or(records.where(source_event: event))
                  when "invoice" then records.where(sponsor_id: event.sponsors.select(:id))
                  when "check" then records.where(lob_address_id: event.lob_addresses.select(:id))
                  when "tax_form" then records.joins(:legal_entity).where(legal_entities: { managing_event_id: event.id })
                  when "ledger_item" then records.joins(:primary_mapping).where(ledger_mappings: { ledger_id: event.ledger.id })
                  when "receipt", "contract"
                    records.where(id: records.filter_map { |record| record.id if event_for(record)&.id == event.id })
                  else records.where(event:)
                  end
      end

      records = status_field ? records.where(status_field => status) : records.none if status.present?
      query_fields -= [:memo] if type == "paypal_transfer" && !context.staff_read?
      if query.present? && type == "recurring_donation"
        match = "%#{model.sanitize_sql_like(query)}%"
        records = records.where(anonymous: false).where("name ILIKE ?", match)
      elsif query.present? && query_fields.empty?
        records = records.none
      elsif query.present?
        match = "%#{model.sanitize_sql_like(query)}%"
        records = records.where(query_fields.map { |field| "#{model.quoted_table_name}.#{field} ILIKE :match" }.join(" OR "), match:)
      end

      records
    end

  end
end
