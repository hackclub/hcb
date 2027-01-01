# frozen_string_literal: true

# Where someone types the code a device shows them. An app that uses the v5 API
# also gets the consent screen's choices before anything is approved.
class OauthDeviceAuthorizationsController < Doorkeeper::DeviceAuthorizationGrant::DeviceAuthorizationsController
  include ApiAuthorizationConsent

  skip_verify_authorized # Doorkeeper makes sure someone is signed in, and they only decide for themselves

  layout "application"

  def authorize
    @device_grant = device_grant_model.find_by(user_code: user_code.presence)
    return super if @device_grant.nil? || @device_grant.expired? || !v5_consent?(@device_grant.application)
    return render :consent unless params[:approve] == "true"

    @authorization = build_authorization(@device_grant.application, @device_grant.scopes)
    return render :consent, status: :unprocessable_content if @authorization.invalid?

    device_grant_model.transaction do
      @device_grant.lock!
      # Someone else can't approve the same code meanwhile
      next if @device_grant.user_code != user_code

      @authorization.save!
      @device_grant.update!(api_authorization: @authorization, scopes: @authorization.scopes)
      super
    end
    authorization_error_response(:invalid_user_code) unless performed?
  end

end
