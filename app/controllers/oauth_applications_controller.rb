# frozen_string_literal: true

class OauthApplicationsController < Doorkeeper::ApplicationsController
  skip_verify_authorized # access is gated by Doorkeeper's admin_authenticator

  def regenerate_secret
    set_application
    unless @application.confidential?
      flash[:notice] = I18n.t(:not_confidential, scope: i18n_scope(:regenerate_secret))
      return redirect_to oauth_application_url(@application)
    end

    @application.renew_secret
    @application.save!

    flash[:notice] = I18n.t(:notice, scope: i18n_scope(:regenerate_secret))
    flash[:application_secret] = @application.plaintext_secret

    redirect_to oauth_application_url(@application)
  end

  private

  def application_params
    owner_email = params.dig(:doorkeeper_application, :owner_email)
    return super if owner_email.nil?

    @owner ||= User.find_or_create_by!(email: owner_email)
    super.merge(owner: @owner)
  end

end
