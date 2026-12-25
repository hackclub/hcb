# frozen_string_literal: true

module AdminMcp
  module Redactor
    CREDENTIAL_COLUMN_PATTERN = /token|secret|password|digest|otp|totp|webauthn|login_code|backup_code|session_token|api_key|credential|signing_url|client_secret|plaid_access|private_key/i
    SENSITIVE_FIELDS = {
      "User"        => %w[birthday phone phone_number email recipient_email].freeze,
      "Tax::Form"   => %w[tax_id tin ssn].freeze,
      "BankAccount" => %w[account_number routing_number bank_account_number].freeze,
      "Address"     => %w[address street_address home_address payout_address billing_address].freeze,
    }.freeze

    module_function

    def credential_field?(name)
      CREDENTIAL_COLUMN_PATTERN.match?(name.to_s.underscore)
    end

    def sensitive_field?(name)
      name = name.to_s.underscore.sub(/_(?:ciphertext|bidx|hash)\z/, "")
      SENSITIVE_FIELDS.values.any? { |fields| fields.include?(name) } || name.match?(/(?:\A|_)address_(?:city|country|line_?[12]|postal_code|state)\z/)
    end

    def redact_sensitive(record:, field:, value:, user_can_see:)
      return :omit if credential_field?(field)
      return if value.nil?

      if user_can_see
        {
          "_hidden"      => true,
          "reason"       => "sensitive_data_requires_approval",
          "field"        => field.to_s,
          "record_type"  => record.class.name,
          "record_id"    => record.id,
          "request_tool" => "request_sensitive_data_access",
        }
      else
        { "_hidden" => true, "reason" => "not_authorized" }
      end
    end

    def redact_arguments(value)
      case value
      when Hash
        value.to_h { |key, argument| [key, credential_field?(key) || sensitive_field?(key) ? "[REDACTED]" : redact_arguments(argument)] }
      when Array
        value.map { |argument| redact_arguments(argument) }
      when String
        value.gsub(/hcb_amcp_[0-9a-f]{64}/, "[REDACTED]")
      else
        value
      end
    end

  end
end
