# frozen_string_literal: true

class WebauthnCredentialsController < ApplicationController
  def register_options
    user = User.friendly.find(params[:user_id])

    authorize! user, to: :register_webauthn?

    if !user.webauthn_id
      user.update!(webauthn_id: WebAuthn.generate_user_id)
    end

    options = WebAuthn::Credential.options_for_create(
      user: { id: user.webauthn_id, name: user.email, display_name: user.name },
      exclude: user.webauthn_credentials.pluck(:webauthn_id),
      authenticator_selection: { authenticator_attachment: params[:type], resident_key: "preferred", user_verification: "preferred" }
    )

    session[:webauthn_challenge] = options.challenge

    render json: options
  end

  def create
    user = User.friendly.find(params[:user_id])

    authorize! user, to: :register_webauthn?

    webauthn_credential = begin
      WebAuthn::Credential.from_create(JSON.parse(params[:credential].to_s)).tap do |credential|
        credential.verify(session.delete(:webauthn_challenge))
      end
    rescue => e # the gem raises more than WebAuthn::Error on a malformed credential
      Rails.error.report e
      return redirect_back fallback_location: edit_user_path(user), flash: { error: "Something went wrong registering a passkey or security key." }
    end

    begin
      user.webauthn_credentials.create!(
        webauthn_id: webauthn_credential.id,
        public_key: webauthn_credential.public_key,
        sign_count: webauthn_credential.sign_count,
        name: params[:name].presence || "#{browser.name} on #{browser.platform.name}",
        authenticator_type: params[:type]
      )
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      # Everything else is set above, so this is the key's ID being taken: by
      # the validation, or by the index when two requests race.
      return redirect_back fallback_location: edit_user_path(user), flash: { error: "That passkey or security key is already set up on an HCB account." }
    end

    redirect_back fallback_location: edit_user_path(user), flash: { success: "Passkey or security key registered!" }
  end

  def destroy
    credential = WebauthnCredential.find(params[:id])

    authorize! credential

    credential.destroy

    redirect_back fallback_location: edit_user_path(params[:user_id]), flash: { success: "Passkey or security key deleted." }
  end

end
