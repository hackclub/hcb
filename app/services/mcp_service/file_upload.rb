# frozen_string_literal: true

require "base64"
require "digest"

module McpService
  # Helpers for the MCP File Uploads extension (`io.modelcontextprotocol/files`).
  # Out-of-band only: clients upload raw bytes to a short-lived signed PUT URL
  # (`McpReceiptsController#stage`) backed by an unattached ActiveStorage::Blob,
  # then retry `upload_receipt` with `requestState` to finalize it into a Receipt.
  module FileUpload
    EXTENSION_ID = "io.modelcontextprotocol/files"
    TARGET_EXPIRES_IN = 10.minutes
    STATE_EXPIRES_IN = 15.minutes
    UPLOAD_TOKEN_PURPOSE = :mcp_staged_receipt_upload
    BLOB_KEY_PREFIX = "mcp_staged_"
    STAGED_UPLOADS_PER_WINDOW = 60
    STAGED_UPLOAD_WINDOW = 10.minutes
    LOOPBACK_HOSTS = ["localhost", "127.0.0.1", "::1", "[::1]"].freeze

    # SEP-2322 `input_required` result carrying upload targets in `_meta`.
    class UploadRequestResult < MCP::Server::InputRequiredResult
      def initialize(request_state:, uploads:)
        @uploads = uploads
        super(request_state:)
      end

      def to_h
        super.merge(_meta: { EXTENSION_ID => { uploads: @uploads } })
      end

    end

    module_function

    def extension_settings(server_context)
      return unless server_context&.modern?

      extensions = read_key(server_context.client_capabilities, :extensions)
      settings = read_key(extensions, EXTENSION_ID)
      return unless settings.is_a?(Hash) && read_key(settings, :revision).nil?

      settings
    end

    def extension_enabled?(server_context)
      !extension_settings(server_context).nil?
    end

    def upload_enabled?(server_context)
      settings = extension_settings(server_context)
      !settings.nil? && !read_key(settings, :upload).nil?
    end

    def request_state_security
      key = Rails.application.key_generator.generate_key("mcp_request_state", MCP::Server::RequestStateSecurity::KEY_BYTES)
      MCP::Server::RequestStateSecurity.new(key:, ttl: STATE_EXPIRES_IN.to_i, audience: "hcb-mcp")
    end

    def allowed_declared_mime_type?(mime_type, user:)
      mime_type == "application/octet-stream" ||
        mime_type == "application/pdf" ||
        mime_type.start_with?("image/") ||
        (mime_type == "text/csv" && user&.auditor?)
    end

    def blob_key(upload_id)
      "#{BLOB_KEY_PREFIX}#{upload_id}"
    end

    def consumed_cache_key(upload_id)
      "mcp_file_upload:consumed:#{upload_id}"
    end

    def digest_matches?(actual_sha256, digest)
      return true if digest.nil?

      expected = read_key(digest, :value)
      read_key(digest, :algorithm) == "sha-256" && expected.is_a?(String) && expected.present? &&
        ActiveSupport::SecurityUtils.secure_compare(actual_sha256, expected)
    end

    def issue_target(context:, ledger_item:, file:, upload_id:, target_expires_at:, state_expires_at:)
      token = upload_token_verifier.generate(
        {
          "blob_key"           => blob_key(upload_id),
          "api_token_id"       => context.token.id,
          "user_id"            => context.user.id,
          "ledger_item_id"     => ledger_item&.id,
          "expected_size"      => read_key(file, :size).to_i,
          "expected_name"      => read_key(file, :name),
          "expected_mime_type" => read_key(file, :mimeType),
          "expected_digest"    => read_key(read_key(file, :digest), :value),
          "state_expires_at"   => state_expires_at.to_i
        },
        expires_at: target_expires_at,
        purpose: UPLOAD_TOKEN_PURPOSE
      )

      {
        fileId: read_key(file, :id),
        url: Serializer.url_helpers.mcp_staged_receipt_url(token:, protocol: target_protocol),
        method: "PUT",
        headers: { "Content-Type" => "application/octet-stream" },
        credentials: "omit",
        expiresAt: target_expires_at.utc.iso8601
      }
    end

    def verify_upload_token(token)
      payload = upload_token_verifier.verified(token.to_s, purpose: UPLOAD_TOKEN_PURPOSE)
      return unless payload.is_a?(Hash) && payload["state_expires_at"].is_a?(Integer) && Time.current.to_i <= payload["state_expires_at"]

      api_token = ApiToken.find_by(id: payload["api_token_id"])
      return if api_token.nil? || api_token.user_id != payload["user_id"]

      ledger_item = Ledger::Item.find_by(id: payload["ledger_item_id"]) if payload["ledger_item_id"]
      return if payload["ledger_item_id"] && ledger_item.nil?

      payload.merge("api_token" => api_token, "ledger_item" => ledger_item)
    end

    def upload_token_verifier
      Rails.application.message_verifier(UPLOAD_TOKEN_PURPOSE)
    end

    def target_protocol
      return "https" if Rails.application.config.force_ssl

      host = Rails.application.routes.default_url_options[:host].to_s.split(":").first
      LOOPBACK_HOSTS.include?(host) ? "http" : "https"
    end

    def read_key(hash, key)
      return unless hash.is_a?(Hash)

      value = hash[key.to_sym]
      value.nil? ? hash[key.to_s] : value
    end

  end
end
