# frozen_string_literal: true

require "jwt"

module Api
  module V5
    # Proves to Intercom who is chatting in the mobile app: a JWT signed with the
    # secret we share with them.
    class IntercomIdentity
      LIFETIME = 1.hour

      attr_reader :expires_at

      def initialize(user)
        @user = user
        @expires_at = LIFETIME.from_now
      end

      def token
        secret = Credentials.fetch(:INTERCOM, :IDENTITY_VERIFICATION_SECRET)
        raise Api::V5::Error.service_unavailable if secret.blank?

        JWT.encode({ user_id: @user.public_id, email: @user.email, exp: expires_at.to_i }, secret, "HS256")
      end

    end
  end
end
