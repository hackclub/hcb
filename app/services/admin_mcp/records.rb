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
      context.allowed_to_read?(record, record.is_a?(Event) ? :view_as_team? : :show?)
    end

    def relation(type, query:, event_id:, status:)
      model, query_fields, status_field, = definition(type)
      records = model.all
      if event_id
        event = find!("event", event_id)
        records = case type
                  when "event" then records.where(id: event.id)
                  when "canonical_transaction" then event.canonical_transactions
                  when "user" then records.where(id: event.users.select(:id))
                  when "disbursement" then records.where(event:).or(records.where(source_event: event))
                  else records.where(event:)
                  end
      end

      records = status_field ? records.where(status_field => status) : records.none if status.present?
      if query.present?
        match = "%#{model.sanitize_sql_like(query)}%"
        records = records.where(query_fields.map { |field| "#{model.quoted_table_name}.#{field} ILIKE :match" }.join(" OR "), match:)
      end

      records
    end

  end
end
