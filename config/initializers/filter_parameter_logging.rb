# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  # Anchored: filter keys match as substrings, so a bare :tin would also redact
  # `routing_number` and `destination_*`, and a bare :ein would redact `being`.
  /\A(us_?)?f?tin\z/i, /\Aein\z/i,
  # Contact details from the public AI safety inquiry form (name, message, ref).
  /\Aai_safety_inquiry\z/,
  # Receipts given to the MCP server, which can show card numbers: links
  # given to upload_receipt_from_url (which often work without signing in),
  # inline files and continuation state for `io.modelcontextprotocol/files`,
  # and the base64 files clients sent before upload_receipt switched to
  # upload URLs (McpService::ReceiptUpload), in case one still does.
  /\Afile_url\z/, /\Afile_base64\z/, /\Adownload_url\z/, /\ArequestState\z/, "file.data"
]
