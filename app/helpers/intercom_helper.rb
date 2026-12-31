# frozen_string_literal: true

module IntercomHelper
  # Data attributes that make the help button open Intercom's chat widget. When
  # this is empty, the button is a plain link to the help center.
  #
  # The token signs this person in to their support chats, so it's only for
  # verified users, and never for an admin impersonating one.
  def intercom_data
    app_id = Credentials.fetch(:INTERCOM, :APP_ID).presence
    secret = Credentials.fetch(:INTERCOM, :API_SECRET).presence
    return {} unless app_id && secret && signed_in? && !current_session.impersonated?
    return {} unless Flipper.enabled?(:intercom_widget_2026_12_26, current_user)

    token = JWT.encode({ user_id: current_user.public_id, email: current_user.email, exp: 1.hour.from_now.to_i }, secret, "HS256")

    {
      controller: "intercom",
      action: "turbo:reload@window->intercom#forget",
      intercom_settings_value: {
        app_id:,
        intercom_user_jwt: token,
        name: current_user.name,
        created_at: current_user.created_at.to_i,
        custom_launcher_selector: "#support-trigger",
        hide_default_launcher: true,
      }
    }
  end
end
