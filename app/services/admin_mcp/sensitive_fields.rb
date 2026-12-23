# frozen_string_literal: true

module AdminMcp
  module SensitiveFields
    RULES = {
      "ach_transfer" => { "account_number" => :view_account_routing_numbers?, "routing_number" => :view_account_routing_numbers? },
      "event"        => { "address" => :edit? },
      "user"         => { "birthday" => :edit?, "phone_number" => :edit? },
    }.freeze

    module_function

    def rules(record)
      RULES.fetch(Records.type_for(record), {})
    end

    def visible?(record, field, context:)
      rule = rules(record)[field]
      rule.present? && !Redactor.credential_field?(field) && context.authz.allowed_to?(rule, record)
    end

    def hidden_fields(record, context:)
      rules(record).each_key.with_object({}) do |field, fields|
        next if Redactor.credential_field?(field)

        allowed = visible?(record, field, context:)
        fields[field] = Redactor.redact_sensitive(record:, field:, value: allowed ? record.public_send(field) : true, user_can_see: allowed)
      end
    end

  end
end
