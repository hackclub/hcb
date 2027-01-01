# frozen_string_literal: true

# What the consent screen and the device page share for apps that use the v5
# API: the person picks which organizations the app gets, and can cap how much
# one payment can be.
module ApiAuthorizationConsent
  extend ActiveSupport::Concern

  included do
    helper_method :v5_consent?
  end

  private

  # AI apps share one application, and move to v5 one person at a time.
  def v5_consent?(application)
    application.api_version == 5 || (mcp_application?(application) && Flipper.enabled?(:mcp_v5_2026, current_user))
  end

  def mcp_application?(application) = application.uid == McpService::OauthApplication::UID

  def build_authorization(application, requested_scopes)
    authorization = ApiAuthorization.new(user: current_user, application:, kind: :oauth, scopes: consented_scopes(application, requested_scopes).join(" "))
    assign_consent(authorization)
  end

  def consented_scopes(application, requested_scopes)
    return requested_scopes.to_s.split unless mcp_application?(application)

    # The person decides what an AI app can do, whatever it asked for
    preset = Api::V5::Mcp.preset(params[:access]) || Api::V5::Mcp.default_preset
    preset.scopes + [McpController::SCOPE]
  end

  def assign_consent(authorization)
    authorization.all_organizations = params[:all_organizations] != "false"
    authorization.payment_limit_cents = payment_limit_param unless authorization.first_party?
    unless authorization.all_organizations?
      Event.where_public_id(Array(params[:organization_ids]).map(&:to_s)).each { |event| authorization.api_authorization_organizations.build(event:) }
    end
    authorization
  end

  # nil for no limit. Something that isn't an amount is refused by the model
  # rather than read as no limit.
  def payment_limit_param
    limit = params[:payment_limit].to_s.delete("$, ")
    return if limit.empty?

    limit.match?(/\A\d+(\.\d{1,2})?\z/) ? (limit.to_d * 100).to_i : -1
  end
end
