# frozen_string_literal: true

module AdminMcp
  module SensitiveFields
    ADDRESS_FIELDS = %w[address_line1 address_line2 address_city address_state address_postal_code address_country].freeze
    TIN_STATUS_FIELDS = %w[tin_type tin_verified].freeze
    TIN_FIELDS = %w[tax_id tin].freeze
    RULES = {
      "ach_transfer"      => { "account_number" => :view_account_routing_numbers?, "routing_number" => :view_account_routing_numbers?, "recipient_email" => :view_recipient_details? },
      "event"             => { "address" => :edit?, "street_address" => :edit?, "account_number" => :account_number?, "bank_details" => :account_number? },
      "user"              => { "birthday" => :edit?, "phone_number" => :edit?, "email" => :edit?, "billing_address" => :edit_address? },
      "card_grant"        => { "recipient_email" => :view_email?, "billing_address" => :edit_address? },
      "check"             => { "street_address" => :show? },
      "increase_check"    => { "recipient_address" => :view_processing_tools?, "recipient_email" => :view_processing_tools? },
      "wire"              => { "account_number" => :view_processing_tools?, "bic_code" => :view_processing_tools?, "address" => :view_processing_tools?, "recipient_email" => :view_processing_tools? },
      "wise_transfer"     => { "address" => :view_processing_tools?, "recipient_email" => :view_processing_tools? },
      "paypal_transfer"   => { "recipient_email" => :view_processing_tools? },
      "event_application" => ADDRESS_FIELDS.index_with(:show?),
      "tax_form"          => (ADDRESS_FIELDS + TIN_STATUS_FIELDS).index_with(:download?).merge(TIN_FIELDS.index_with(:show_masked_tin?)),
    }.freeze
    DASHBOARD_ONLY = {
      "ach_transfer"      => { "recipient_phone" => :view_recipient_details? },
      "donation"          => { "donor_email" => :view_donor_details?, "payment_card_expiration" => :view_donor_details?, "payment_details" => :show? },
      "event_application" => { "cosigner_email" => :show? },
      "invoice"           => {
        "sponsor_contact_email"   => :view_sponsor_details?, "sponsor_address" => :view_sponsor_details?,
        "payment_card_expiration" => :view_sponsor_details?, "manual_payment_evidence" => :view_sponsor_details?,
      },
      "stripe_card"       => { "shipping_address" => :view_cardholder_address?, "tracking_number" => :view_cardholder_address? },
      "tax_form"          => { "tax_document" => :download? },
    }.freeze

    module_function

    def rules(record)
      RULES.fetch(Records.type_for(record), {})
    end

    def untrusted_value?(value)
      case value
      when String, Date then true
      when Hash then value.values.any? { |entry| untrusted_value?(entry) }
      when Array then value.any? { |entry| untrusted_value?(entry) }
      else false
      end
    end

    def visible?(record, field, context:)
      return true if record.is_a?(User) && field == "email" && teammate_email_visible?(record, context:)
      return true if record.is_a?(Check) && field == "street_address" && Records.readable?(record, context:)
      return true if dashboard_transfer_field?(record, field) && Records.transfer_dashboard_visible?(record, context:)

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

    def dashboard_transfer_field?(record, field)
      case record
      when IncreaseCheck then field.in?(%w[recipient_address recipient_email])
      when Wire, WiseTransfer, PaypalTransfer then field == "recipient_email"
      else false
      end
    end

    def teammate_email_visible?(user, context:)
      user.organizer_positions.includes(:event).any? do |position|
        context.record_in_scope?(position.event) && context.authz.allowed_to?(:view_email?, position)
      end
    end

    def hidden_fields(record, context:)
      fields = rules(record).each_key.with_object({}) do |field, fields|
        next if Redactor.credential_field?(field)
        next if record.is_a?(CardGrant) && field == "billing_address" && value(record, field).blank?

        allowed = visible?(record, field, context:)
        tax_identifier = record.is_a?(Tax::Form) && TIN_FIELDS.include?(field)
        field_value = allowed && !tax_identifier && field != "bank_details" ? value(record, field) : true
        fields[field] = Redactor.redact_sensitive(record:, field:, value: field_value, user_can_see: allowed)
      end
      DASHBOARD_ONLY.fetch(Records.type_for(record), {}).each do |field, rule|
        fields[field] = dashboard_only(context.authz.allowed_to?(rule, record))
      end
      if record.is_a?(Receipt)
        allowed = Records.readable?(record, context:)
        %w[receipt_file receipt_text card_last_four].each { |field| fields[field] = dashboard_only(allowed) }
      end
      if record.is_a?(CardGrant) && (card = record.stripe_card)
        fields["card_details"] = dashboard_only(card.user == context.effective_user && card.virtual?)
      end
      fields
    end

    def dashboard_only(allowed)
      { "_hidden" => true, "reason" => allowed ? "available_in_dashboard_only" : "not_authorized" }
    end

    def value(record, field)
      case field
      when "tax_id", "tin"
        masked = record.masked_tin.presence
        return "Not on file" unless masked

        "XXXX#{masked.last(4)}"
      when "recipient_email" then record.is_a?(CardGrant) ? record.email : record.recipient_email
      when "bank_details"
        record.slice(:account_number, :routing_number, :bic_code).compact.presence
      when "recipient_address", "street_address"
        record.is_a?(Check) ? record.lob_address&.address_text : record.address
      when "address"
        return record.address unless record.is_a?(Wire) || record.is_a?(WiseTransfer)

        record.slice(*ADDRESS_FIELDS.excluding("address_country"), :recipient_country).compact.presence
      when "billing_address"
        user = record.is_a?(CardGrant) ? record.user : record
        address = user&.stripe_cardholder
        address.slice(*ADDRESS_FIELDS).compact if address&.address_line1.present?
      else record.public_send(field)
      end
    end

  end
end
