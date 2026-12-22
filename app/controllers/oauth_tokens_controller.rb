# frozen_string_literal: true

class OauthTokensController < Doorkeeper::TokensController
  private

  # `POST /api/v4/oauth/revoke` is how apps (like HCB Mobile) sign out, so log
  # it here. Refreshing a token also revokes the old one, but that goes
  # through the model, not this endpoint, and isn't logged.
  #
  # Doorkeeper decides whether and how to revoke; this only logs a token that
  # went from usable to revoked. It relies on `token`, which Doorkeeper 5.8
  # defines here as the access token row behind either an access token or a
  # refresh token, so revoking by either logs that row once.
  def revoke_token
    revoked_token = token
    was_revoked = revoked_token&.revoked?

    super

    # An app can sign out before using the token it last refreshed to. The token
    # that one replaced still works then, so revoke it too.
    revoked_token.revoke_previous_refresh_token! if revoked_token&.revoked?

    revoked_token.create_signed_out_activity if revoked_token && !was_revoked && revoked_token.revoked?
  end

end
