# frozen_string_literal: true

class OauthApplicationsController < Doorkeeper::ApplicationsController
  skip_after_action :verify_authorized # access is gated by Doorkeeper's admin_authenticator

  # MCP clients register themselves (CIMD / dynamic registration), so they'd
  # bury the apps we issue by hand.
  def index
    @applications = Doorkeeper::Application.not_mcp_clients.ordered_by(:created_at)

    respond_to do |format|
      format.html
      format.json { head :no_content }
    end
  end

  private

  def application_params
    owner_email = params.dig(:doorkeeper_application, :owner_email)
    return super if owner_email.nil?

    @owner ||= User.find_or_create_by!(email: owner_email)
    super.merge(owner: @owner)
  end

end
