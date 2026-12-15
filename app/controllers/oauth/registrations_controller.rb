# frozen_string_literal: true

module Oauth
  # OAuth 2.0 Dynamic Client Registration (RFC 7591) for MCP clients that
  # don't support Client ID Metadata Documents yet. Anyone can register, so
  # what they get is deliberately narrow: an untrusted MCP client capped to
  # HcbMcp::SCOPES, which still needs a signed-in user's consent (with PKCE)
  # before it can do anything. Rate limited in config/initializers/rack_attack.rb.
  class RegistrationsController < ActionController::API
    before_action :require_launched

    def create
      metadata = JSON.parse(request.raw_post.presence || "{}")
      attributes = HcbMcp::ClientRegistration.application_attributes(metadata, registration_type: "dcr")
      application = Doorkeeper::Application.create!(attributes)

      response.headers["Cache-Control"] = "no-store"
      render status: :created, json: {
        client_id: application.uid,
        client_id_issued_at: application.created_at.to_i,
        client_name: application.name,
        client_uri: application.client_uri,
        redirect_uris: application.redirect_uri.split,
        grant_types: %w[authorization_code refresh_token],
        response_types: %w[code],
        token_endpoint_auth_method: application.confidential? ? (metadata["token_endpoint_auth_method"].presence || "client_secret_basic") : "none",
        scope: application.scopes.to_s,
        **(application.confidential? ? { client_secret: application.plaintext_secret || application.secret, client_secret_expires_at: 0 } : {}),
      }.compact
    rescue JSON::ParserError
      render_error "invalid_client_metadata", "The request body must be a JSON object"
    rescue HcbMcp::ClientRegistration::Error => e
      render_error(e.message.start_with?("Redirect URI", "redirect_uris") ? "invalid_redirect_uri" : "invalid_client_metadata", e.message)
    rescue ActiveRecord::RecordInvalid => e
      render_error "invalid_client_metadata", e.record.errors.full_messages.to_sentence
    end

    private

    def render_error(error, description)
      render status: :bad_request, json: { error:, error_description: description }
    end

    def require_launched
      head :not_found unless HcbMcp.launched?
    end

  end
end
