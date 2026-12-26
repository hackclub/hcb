# frozen_string_literal: true

class TaxbanditsService
  # TaxBandits' response keys for the GET endpoint the form data under a slightly different
  # casing than the "FormType" value itself (e.g. "FormW8BEN" -> "FormW8Ben").
  TAXBANDITS_FORM_DATA_KEYS = {
    "FormW9"     => "FormW9",
    "FormW8BEN"  => "FormW8Ben",
    "FormW8BENE" => "FormW8BenE",
    "FormW8ECI"  => "FormW8ECI",
    "FormW8IMY"  => "FormW8IMY",
    "FormW8EXP"  => "FormW8EXP"
  }.freeze

  def self.create_whcertificate(id:, name:)
    response = taxbandits_client.post("WhCertificate/RequestByUrl") do |req|
      req.body = {
        "Recipient" => {
          "PayeeRef"      => id,
          "Name"          => name,
          "IsTINMatching" => true
        },
        "CustomizationId": Credentials.fetch(:TAXBANDITS, :CUSTOMIZATION_ID)
      }.to_json
    end

    response.body
  end

  # Bounded under Rack::Timeout's 30s (config/initializers/rack_timeout.rb), so
  # a slow TaxBandits (which may fetch the PdfUrl mid-request) raises a
  # Faraday::TimeoutError the caller can treat as an uncertain outcome, rather
  # than Rack::Timeout's exception, which descends from Exception and skips
  # every `rescue => e`.
  CREATE_TIMEOUT = 20

  def self.create_from_data(payload)
    response = taxbandits_client.post("WhCertificate/Create") do |req|
      req.options.timeout = CREATE_TIMEOUT
      req.body = payload.to_json
    end

    response.body
  end

  # Returns the full, unmasked TIN. Only Tax::Form#import_taxbandits_data and
  # Tax::TaxbanditsImportService (through Tax::Form#assign_taxbandits_submission)
  # may call this, and only to fingerprint the TIN; nothing else in HCB may touch
  # it. (The PDF download and ConfigurationIntegrity::Taxbandits::MaskedTinCheckJob
  # read the submission only for its PDF URL.)
  def self.get_submission(payee_ref)
    Rails.logger.info("TaxBandits: get_submission for PayeeRef=#{payee_ref} by current_user_id=#{Current.user&.id || "nil"}")
    taxbandits_client.get("WhCertificate/Get?PayeeRef=#{payee_ref}").body
  end

  # Returns the TIN already masked by TaxBandits.
  def self.get_list_entry(payee_ref)
    Rails.logger.info("TaxBandits: get_list_entry for PayeeRef=#{payee_ref} by current_user_id=#{Current.user&.id || "nil"}")
    submissions = taxbandits_client.get("WhCertificate/List?PayeeRef=#{payee_ref}").body

    submissions["WhcertificateRecords"]&.first
  end

  # One page of WhCertificate/List: every certificate (optionally only those
  # under one PayeeRef, or in one status), with TINs masked by TaxBandits.
  # Returns the response body: { "WhcertificateRecords" => [...],
  # "Pagination" => { "TotalPages", "Page", ... } }.
  # https://developer.taxbandits.com/docs/whcertificate/list
  def self.list_whcertificates(payee_ref: nil, status: nil, page: 1, page_size: 100)
    Rails.logger.info("TaxBandits: list_whcertificates (PayeeRef=#{payee_ref || "any"}, page #{page}) by current_user_id=#{Current.user&.id || "nil"}")
    query = { PayeeRef: payee_ref, WhCertificateStatus: status, Page: page, PageSize: page_size }.compact

    taxbandits_client.get("WhCertificate/List", query).body
  end

  def self.get_status(payee_ref)
    statuses = taxbandits_client.get("WhCertificate/Status?PayeeRef=#{payee_ref}").body

    statuses["Status"]&.first
  end

  def self.taxbandits_client
    @taxbandits_client || begin
      Faraday.new(url: Rails.env.development? ? "https://testapi.taxbandits.com/v1.7.3/" : "https://api.taxbandits.com/v1.7.3/") do |faraday|
        faraday.response :json
        faraday.response :raise_error
        faraday.adapter Faraday.default_adapter
        faraday.headers["Authorization"] = "Bearer #{taxbandits_access_token}"
        faraday.headers["Referer"] = Credentials.fetch(:TAXBANDITS, :DOMAIN_ID)
        faraday.headers["Content-Type"] = "application/json"
      end
    end
  end

  ACCESS_TOKEN_CACHE_KEY = "taxbandits_access_token:encrypted"
  ACCESS_TOKEN_TTL = 50.minutes

  # The access token is shared across processes through Rails.cache (Redis), but
  # it's stored encrypted with a key derived from secret_key_base, so a dump of
  # Redis alone doesn't hand over a working TaxBandits credential.
  def self.taxbandits_access_token
    token = decrypt_access_token(Rails.cache.read(ACCESS_TOKEN_CACHE_KEY))
    return token if token.present?

    token = fetch_access_token
    Rails.cache.write(ACCESS_TOKEN_CACHE_KEY, access_token_encryptor.encrypt_and_sign(token, expires_in: ACCESS_TOKEN_TTL, purpose: :taxbandits_access_token), expires_in: ACCESS_TOKEN_TTL)
    token
  end

  # nil when the entry is missing or can't be trusted (not a String, tampered
  # with, expired, or encrypted under a since-rotated secret_key_base), so the
  # caller fetches a fresh token. MessageEncryptor raises NoMethodError or
  # ArgumentError, not InvalidMessage, on a non-String.
  def self.decrypt_access_token(encrypted)
    return nil unless encrypted.is_a?(String)

    access_token_encryptor.decrypt_and_verify(encrypted, purpose: :taxbandits_access_token)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature
    nil
  end

  def self.access_token_encryptor
    @access_token_encryptor ||= ActiveSupport::MessageEncryptor.new(
      Rails.application.key_generator.generate_key("taxbandits_access_token", ActiveSupport::MessageEncryptor.key_len)
    )
  end

  def self.fetch_access_token
    payload = {
      iss: Credentials.fetch(:TAXBANDITS, :CLIENT_ID),
      sub: Credentials.fetch(:TAXBANDITS, :CLIENT_ID),
      aud: Credentials.fetch(:TAXBANDITS, :USER_TOKEN),
      iat: Time.now.to_i
    }

    signature = JWT.encode(payload, Credentials.fetch(:TAXBANDITS, :CLIENT_SECRET), "HS256")

    oauth_response = Faraday.new(url: Rails.env.development? ? "https://testoauth.expressauth.net" : "https://oauth.expressauth.net") do |conn|
      conn.response :json
      conn.response :raise_error
      conn.headers["Authentication"] = signature
      conn.headers["Referer"] = Credentials.fetch(:TAXBANDITS, :DOMAIN_ID)
      conn.adapter Faraday.default_adapter
    end.get("/v2/tbsauth")

    token = oauth_response.body["AccessToken"]
    raise "TaxBandits auth failed: no AccessToken in response" if token.blank?

    token
  end

  private_class_method :decrypt_access_token, :access_token_encryptor, :fetch_access_token

end
