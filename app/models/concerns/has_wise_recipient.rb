# frozen_string_literal: true

module HasWiseRecipient
  extend ActiveSupport::Concern

  included do
    include CountryEnumable
    has_country_enum(field: :recipient_country)

    before_validation(:normalize_wise_recipient_id)
    validates(:wise_recipient_id, format: { with: WISE_RECIPIENT_ID_FORMAT, message: "is not a valid Wise recipient ID" }, allow_nil: true)

    validate do
      if POSTAL_CODE_FORMATS[recipient_country&.to_sym] && !address_postal_code.match(POSTAL_CODE_FORMATS[recipient_country.to_sym])
        errors.add(:address_postal_code, "does not meet the required format for this country")
      end
    end

    validate do
      unless currency.in?(AVAILABLE_CURRENCIES)
        errors.add(:currency, "is not supported for Wise transfers")
      end
    end

    # Lets ops finish a transfer that was already in flight before its rail/currency was disabled
    attr_accessor :allow_unsupported_recipient

    # Disable unsupported Wise methods temporarily (Interac / Duitnow / CNY)
    validate on: :create, unless: :allow_unsupported_recipient do
      if unsupported_recipient?
        errors.add(:base, unsupported_recipient_reason)
      end
    end

    # Requirements pulled from https://wise.com/ documentation
    #
    # A field with `show_for_account_types` is only asked for when the
    # `account_type` field is one of those types, and one with
    # `hide_for_account_types` only when it isn't.

    def self.information_required_for(currency)
      fields = []

      fields << {
        type: :text_field,
        key: "account_holder",
        placeholder: "Fiona Hackworth",
        label: "Account holder's full name",
        description: "Must match the name on the bank account exactly"
      }

      fields << {
        type: :segmented_date,
        key: "recipient_birthday",
        placeholder: "MM/DD/YYYY",
        label: "Recipient's date of birth",
        pattern: "\\d{2}/\\d{2}/\\d{4}"
      }

      fields << {
        type: :text_field,
        key: "bank_name",
        placeholder: "Silicon Valley Bank",
        label: "Name of financial institution"
      }

      if currency.in?(%w[AED BGN CHF CZK DKK EGP EUR GBP GEL HUF ILS NOK PKR PLN RON SEK TRY UAH TND])
        fields << { type: :text_field, key: "account_number", placeholder: "TR330006100519786457841326", label: "IBAN" }
      elsif currency.in?(%w[HKD NGN NPR NZD PHP THB])
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "ARS"
        fields << { type: :text_field, key: "account_number", placeholder: "123456789", label: "Account number (CBU)" }
      elsif currency == "AUD"
        fields << { type: :text_field, key: "branch_number", placeholder: "123456", label: "BSB code" }
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "BRL"
        fields << { type: :text_field, key: "branch_number", label: "Branch code" }
        fields << ACCOUNT_NUMBER_FIELD
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Checking": "checking", "Savings": "savings" } }
      elsif currency == "CAD"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Bank Account": "bank_account", "Interac e-Transfer": "interac" } }
        fields << { type: :text_field, key: "institution_number", placeholder: "123", label: "Institution number", hide_for_account_types: %w[interac] }
        fields << { type: :text_field, key: "branch_number", placeholder: "45678", label: "Branch number", hide_for_account_types: %w[interac] }
        fields << { type: :text_field, key: "account_number", placeholder: "123456789", label: "Account number", hide_for_account_types: %w[interac] }
        fields << { type: :text_field, key: "interac_email", placeholder: "fionah@gmail.com", label: "Interac email", show_for_account_types: %w[interac] }
      elsif currency == "CLP"
        fields << ACCOUNT_NUMBER_FIELD
        fields << { type: :text_field, key: "rut_number", placeholder: "12345678-9", label: "RUT number" }
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Checking": "checking", "Savings": "savings", "Demand": "demand" } }
      elsif currency == "CNY"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "AliPay": "alipay", "UnionPay": "unionpay" } }
        fields << { type: :text_field, key: "account_number", label: "UnionPay card", show_for_account_types: %w[unionpay] }
        fields << { type: :text_field, key: "alipay_id", label: "AliPay ID (email or phone number)", show_for_account_types: %w[alipay] }
      elsif currency == "COP"
        fields << ACCOUNT_NUMBER_FIELD
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Checking": "checking", "Savings": "savings" } }
      elsif currency == "IDR"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Bank Account": "bank_account", "goPay": "gopay", "OVO": "ovo", "DANA": "dana", "LinkAja": "linkaja", "ShopeePay": "shopeepay" } }
        fields << { type: :text_field, key: "account_number", label: "Bank account number", show_for_account_types: %w[bank_account] }
        fields << { type: :text_field, key: "mobile_wallet_number", label: "E-wallet number", hide_for_account_types: %w[bank_account] }
      elsif currency == "JPY"
        fields << { type: :text_field, key: "branch_name", label: "Branch name (if applicable)" }
        fields << { type: :select, key: "account_type", label: "Account type", options: { "(Futsuu) Savings/General": "futsuu", "(Chochiku) Savings deposit": "chochiku", "(Touza) Checking/Current": "touza" } }
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "KES"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "M-PESA": "mpesa", "Bank Account": " bank_account" } }
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "KRW"
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "LKR"
        fields << { type: :text_field, key: "branch_name", label: "Branch name" }
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "MAD"
        fields << { type: :text_field, key: "account_number", label: "Account number", description: "24-digit RIB number" }
      elsif currency == "MXN"
        fields << { type: :text_field, key: "account_number", label: "Account number", description: "18-digit CLABE number" }
        fields << { type: :text_field, key: "tax_id", label: "CURP number", description: "18-character CURP" }
      elsif currency == "MYR"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Mobile Number (Duitnow)": "mobile_number_duitnow", "NRIC (Duitnow)": "nirc_duitnow", "BNR (Duitnow)": "bnr_duitnow", "Bank Account": "bank_account" } }
        fields << { type: :text_field, key: "duitnow_id", label: "Duitnow ID", hide_for_account_types: %w[bank_account] }
        fields << { type: :text_field, key: "account_number", label: "Account number", show_for_account_types: %w[bank_account] }
      elsif currency == "SGD"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Bank Account": "bank_account", "PayNow (Phone Number)": "paynow_phone", "PayNow (NRIC)": "paynow_nric" } }
        fields << ACCOUNT_NUMBER_FIELD.merge(show_for_account_types: %w[bank_account])
        fields << { type: :text_field, key: "paynow_phone_number", label: "Phone Number", placeholder: "+6591234567", show_for_account_types: %w[paynow_phone] }
        fields << { type: :text_field, key: "paynow_nric", label: "NRIC", placeholder: "S1234567D", show_for_account_types: %w[paynow_nric] }
      elsif currency == "UYU"
        fields << { type: :select, key: "account_type", label: "Account type", options: { "Checking": "checking", "Savings": "savings" } }
        fields << ACCOUNT_NUMBER_FIELD
        fields << { type: :text_field, key: "tax_id", label: "National ID" }
        fields << { type: :text_field, key: "branch_name", label: "Branch name (if applicable)" }
      elsif currency == "VND"
        fields << { type: :text_field, key: "institution_number", label: "Bank code (BIC/SWIFT)", placeholder: "AAAA-BB-CC-123" }
        fields << ACCOUNT_NUMBER_FIELD
      elsif currency == "ZAR"
        fields << ACCOUNT_NUMBER_FIELD
      end
      return fields
    end

    def self.recipient_information_accessors
      fields = []
      AVAILABLE_CURRENCIES.each do |currency|
        fields += self.information_required_for(currency)
      end
      fields.collect{ |field| field[:key] }.uniq
    end

    store(:recipient_information, accessors: self.recipient_information_accessors)
  end

  class_methods do
    def unsupported_currencies_supported_by_wire
      @unsupported_currencies_supported_by_wire ||= (Wire::AVAILABLE_CURRENCIES - (AVAILABLE_CURRENCIES - UNSUPPORTED_CURRENCIES.keys)).sort
    end
  end

  def unsupported_account_type?
    UNSUPPORTED_ACCOUNT_TYPES.key?(account_type)
  end

  def unsupported_account_type_reason
    HasWiseRecipient.unsupported_account_type_reason(account_type)
  end

  def unsupported_recipient?
    UNSUPPORTED_CURRENCIES.key?(currency) || unsupported_account_type?
  end

  def unsupported_recipient_reason
    UNSUPPORTED_CURRENCIES[currency] || unsupported_account_type_reason
  end

  def wise_recipient_url
    return nil unless wise_recipient_id.present?

    "https://wise.com/recipients/#{CGI.escape(wise_recipient_id)}"
  end

  def recipient_birthday_is_valid_date
    # KRW and ZAR collected this with a native date field before it was universal, so older records hold ISO dates.
    # Maintenance::ConvertIsoWiseRecipientBirthdaysTask rewrites them; once it's run, only MM/DD/YYYY needs accepting.
    format = recipient_birthday.include?("-") ? "%Y-%m-%d" : "%m/%d/%Y"
    date = Date.strptime(recipient_birthday, format)
    errors.add(:recipient_birthday, "can't be in the future") if date > Date.current
  rescue Date::Error
    errors.add(:recipient_birthday, "must be a valid date in MM/DD/YYYY format")
  end

  # Admins paste the recipient's Wise URL (e.g. https://wise.com/recipients/<uuid>?new=undefined),
  # so keep only the UUID
  def normalize_wise_recipient_id
    return unless wise_recipient_id_changed?

    normalized = wise_recipient_id&.strip.presence

    if normalized.nil? || normalized.match?(WISE_RECIPIENT_ID_FORMAT)
      self.wise_recipient_id = normalized
      return
    end

    match = WISE_RECIPIENT_ID_REGEXP.match(normalized)
    self.wise_recipient_id = match[1] if match
  end

  # Postal code formats sourced from https://column.com/docs/international-wires/country-specific-details

  POSTAL_CODE_FORMATS = {
    "US": /\A\d{5}(?:-\d{4})?\z/,
    "CN": /\A\d{6}\z/,
    "JP": /\A\d{3}-\d{4}\z/,
    "FR": /\A\d{5}\z/,
    "DE": /\A\d{5}\z/
  }.freeze

  # Payment rails Wise is currently unable to pay out to. Keys are `account_type`
  # values from `information_required_for`.
  UNSUPPORTED_ACCOUNT_TYPES = {
    "interac"               => "Interac",
    "mobile_number_duitnow" => "Duitnow",
    "nirc_duitnow"          => "Duitnow",
    "bnr_duitnow"           => "Duitnow"
  }.freeze

  def self.unsupported_account_type_reason(account_type)
    rail = UNSUPPORTED_ACCOUNT_TYPES[account_type]
    return nil unless rail

    "Wise transfers via #{rail} are currently not supported due to technical difficulties on Wise's side. We recommend using a local bank transfer via Wise instead. If that isn't possible, please send an international wire."
  end

  # Kept in AVAILABLE_CURRENCIES so existing transfers and payout methods stay valid; only new ones are blocked.
  UNSUPPORTED_CURRENCIES = {
    "CNY" => "Wise transfers in CNY are currently not supported. Please send an international wire instead."
  }.freeze

  ACCOUNT_NUMBER_FIELD = { type: :text_field, key: "account_number", placeholder: "123456789", label: "Account number" }.freeze

  WISE_RECIPIENT_ID_FORMAT = /\A[\h-]{36}\z/
  WISE_RECIPIENT_ID_REGEXP = /wise\.com\/recipients\/([\h-]{36})/

  AVAILABLE_CURRENCIES = %w[AED ARS AUD BGN BRL CAD CHF CLP CNY COP CZK DKK EGP EUR GBP GEL HKD HUF IDR ILS JPY KES KRW LKR MAD MXN MYR NGN NOK NPR NZD PHP PKR PLN RON SEK SGD THB TND TRY UAH UYU VND ZAR].freeze

end
