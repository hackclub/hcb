# frozen_string_literal: true

module AdminMcp
  module SensitiveFields
    ADDRESS_FIELDS = %w[address_line1 address_line2 address_city address_state address_postal_code address_country].freeze
    TIN_STATUS_FIELDS = %w[tin_type tin_verified].freeze
    TIN_FIELDS = %w[tax_id tin].freeze
    RULES = {
      "ach_transfer"      => { "account_number" => :view_account_routing_numbers?, "routing_number" => :view_account_routing_numbers? },
      "event"             => { "address" => :edit?, "street_address" => :edit? },
      "user"              => { "birthday" => :edit?, "phone_number" => :edit?, "email" => :edit?, "billing_address" => :edit_address? },
      "card_grant"        => { "recipient_email" => :view_email?, "billing_address" => :edit_address? },
      "check"             => { "street_address" => :show? },
      "event_application" => ADDRESS_FIELDS.index_with(:show?),
      "tax_form"          => (ADDRESS_FIELDS + TIN_STATUS_FIELDS).index_with(:download?).merge(TIN_FIELDS.index_with(:show_masked_tin?)),
    }.freeze

    module_function

    def rules(record)
      RULES.fetch(Records.type_for(record), {})
    end

    def visible?(record, field, context:)
      rule = rules(record)[field]
      if record.is_a?(Tax::Form) && TIN_FIELDS.include?(field)
        return context.authz.allowed_to?(:download?, record) && context.authz.allowed_to?(rule, record.legal_entity)
      end

      target = if record.is_a?(CardGrant) && field == "billing_address"
                 record.user
               else
                 record
               end
      rule.present? && target.present? && !Redactor.credential_field?(field) && context.authz.allowed_to?(rule, target)
    end

    def hidden_fields(record, context:)
      fields = rules(record).each_key.with_object({}) do |field, fields|
        next if Redactor.credential_field?(field)
        next if record.is_a?(CardGrant) && field == "billing_address" && value(record, field).blank?

        allowed = visible?(record, field, context:)
        tax_identifier = record.is_a?(Tax::Form) && TIN_FIELDS.include?(field)
        fields[field] = Redactor.redact_sensitive(record:, field:, value: allowed && !tax_identifier ? value(record, field) : true, user_can_see: allowed)
      end
      if record.is_a?(Event)
        reason = context.authz.allowed_to?(:account_number?, record) ? "available_in_dashboard_only" : "not_authorized"
        fields["bank_details"] = { "_hidden" => true, "reason" => reason }
      end
      fields
    end

    def value(record, field)
      case field
      when "tax_id", "tin"
        masked = record.masked_tin.presence
        return "Not on file" unless masked

        "XXXX#{masked.last(4)}"
      when "recipient_email" then record.email
      when "street_address" then record.is_a?(Check) ? record.lob_address&.address_text : record.address
      when "billing_address"
        user = record.is_a?(CardGrant) ? record.user : record
        address = user&.stripe_cardholder
        address.slice(*ADDRESS_FIELDS).compact if address&.address_line1.present?
      else record.public_send(field)
      end
    end

  end
end
