# frozen_string_literal: true

module AdminMcp
  module SensitiveFields
    ADDRESS_FIELDS = %w[address_line1 address_line2 address_city address_state address_postal_code address_country].freeze
    TIN_STATUS_FIELDS = %w[tin_type tin_verified].freeze
    RULES = {
      "ach_transfer"      => { "account_number" => :view_account_routing_numbers?, "routing_number" => :view_account_routing_numbers? },
      "event"             => { "address" => :edit?, "street_address" => :edit? },
      "user"              => { "birthday" => :edit?, "phone_number" => :edit?, "email" => :edit?, "billing_address" => :edit_address? },
      "card_grant"        => { "recipient_email" => :view_email?, "billing_address" => :edit_address? },
      "check"             => { "street_address" => :show? },
      "event_application" => ADDRESS_FIELDS.index_with(:show?),
      "tax_form"          => (ADDRESS_FIELDS + TIN_STATUS_FIELDS).index_with(:download?),
    }.freeze

    module_function

    def rules(record)
      RULES.fetch(Records.type_for(record), {})
    end

    def visible?(record, field, context:)
      rule = rules(record)[field]
      target = record.is_a?(CardGrant) && field == "billing_address" ? record.user : record
      rule.present? && target.present? && !Redactor.credential_field?(field) && context.authz.allowed_to?(rule, target)
    end

    def hidden_fields(record, context:)
      rules(record).each_key.with_object({}) do |field, fields|
        next if Redactor.credential_field?(field)
        next if record.is_a?(CardGrant) && field == "billing_address" && value(record, field).blank?

        allowed = visible?(record, field, context:)
        fields[field] = Redactor.redact_sensitive(record:, field:, value: allowed ? value(record, field) : true, user_can_see: allowed)
      end.tap do |fields|
        if record.is_a?(Tax::Form) && record.tin_hash.present?
          fields["tin"] = { "_hidden" => true, "reason" => "not_available_in_mcp" }
        end
      end
    end

    def value(record, field)
      case field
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
