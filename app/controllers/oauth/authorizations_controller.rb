# frozen_string_literal: true

module Oauth
  # Doorkeeper's authorization endpoint, with the extra rules MCP clients (AI
  # assistants) play by: they may identify with a Client ID Metadata Document
  # URL, must use PKCE with S256, can only ask for HCB MCP access (RFC 8707
  # `resource`), and get at most HcbMcp::SCOPES. Every other app is untouched.
  class AuthorizationsController < Doorkeeper::AuthorizationsController
    helper McpHelper

    skip_after_action :verify_authorized # like Doorkeeper's own controllers: who may authorize is Doorkeeper's call

    # new and create are Doorkeeper's.
    before_action :prepare_mcp_client, only: [:new, :create] # rubocop:disable Rails/LexicallyScopedActionFilter
    after_action :track_mcp_onboarding, only: :new # rubocop:disable Rails/LexicallyScopedActionFilter

    private

    def prepare_mcp_client
      client_id = params[:client_id].to_s

      @mcp_application =
        if HcbMcp::ClientMetadataDocument.client_id?(client_id)
          HcbMcp::ClientMetadataDocument.resolve!(client_id)
        else
          Doorkeeper::Application.mcp_clients.find_by(uid: client_id)
        end
      return if @mcp_application.nil?

      unless HcbMcp.enabled_for?(current_user)
        return render_mcp_error("Connecting AI assistants to HCB isn't available for your account yet.", status: :forbidden)
      end

      unless params[:code_challenge].present? && params[:code_challenge_method] == "S256"
        return render_mcp_error("#{@mcp_application.name} must use PKCE (code_challenge_method=S256) to connect to HCB.")
      end

      if params[:resource].present? && params[:resource].to_s.delete_suffix("/") != HcbMcp.resource_url
        return render_mcp_error("#{@mcp_application.name} asked for access to #{params[:resource]}, which HCB doesn't serve. AI assistants can only connect to #{HcbMcp.resource_url}.")
      end

      params[:scope] = HcbMcp.grantable_scopes(params[:scope]).join(" ")
    rescue HcbMcp::ClientMetadataDocument::Error => e
      render_mcp_error("HCB couldn't verify this AI assistant: #{e.message}.")
    end

    def track_mcp_onboarding
      return unless @mcp_application && response.successful?

      HcbMcp::Onboarding.track(current_user, :authorize_started, application: @mcp_application)
    end

    def render_mcp_error(message, status: :bad_request)
      render "oauth/authorizations/mcp_error", locals: { message: }, status:
    end

  end
end
