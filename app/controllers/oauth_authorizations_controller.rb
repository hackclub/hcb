# frozen_string_literal: true

# Doorkeeper's consent screen. For an app that uses the v5 API, approving it
# also records what was approved (see ApiAuthorization).
class OauthAuthorizationsController < Doorkeeper::AuthorizationsController
  include ApiAuthorizationConsent

  skip_verify_authorized # Doorkeeper makes sure someone is signed in, and they only decide for themselves

  def create
    return super unless pre_auth.authorizable? && v5_consent?(pre_auth.client.application)

    @authorization = build_authorization(pre_auth.client.application, pre_auth.scopes)
    return render :new, status: :unprocessable_content if @authorization.invalid?

    # A code without an approval behind it must never exist
    ApiAuthorization.transaction { super }
  end

  # Called by Doorkeeper's after_successful_authorization hook, with the code
  # the app will exchange for a token.
  def link_api_authorization(grant)
    return if @authorization.nil?

    @authorization.save!
    grant.update_columns(api_authorization_id: @authorization.id, scopes: @authorization.scopes)
  end

  private

  # Doorkeeper skips the screen when the app already has a token with the same
  # scopes. That would approve it without saying for which organizations.
  def can_authorize_response? = !v5_consent?(pre_auth.client.application) && super

end
