# frozen_string_literal: true

class OauthTokensController < Doorkeeper::TokensController
  private

  # `POST /api/v4/oauth/revoke` is how apps (like HCB Mobile) sign out, so log
  # it here. Refreshing a token also revokes the old one, but that goes
  # through the model, not this endpoint, and isn't logged.
  def revoke_token
    return unless revocable_token.revocable?

    revocable_token.revoke
    revocable_token.token.create_signed_out_activity
  end

end
