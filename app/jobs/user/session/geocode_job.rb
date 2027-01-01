# frozen_string_literal: true

class User
  class Session
    # Looks up where a session's IP address is. The lookup calls an outside
    # service that can take up to 15 seconds, so nobody should wait on it to
    # sign in.
    class GeocodeJob < ApplicationJob
      queue_as :default

      # @param notify_new_login [Boolean] whether to send the "new login" email,
      #   which includes a map, once the location is known
      def perform(user_session, notify_new_login: false)
        user_session.geocode
        user_session.update_columns(latitude: user_session.latitude, longitude: user_session.longitude)

        User::SessionMailer.new_login(user_session:).deliver_later if notify_new_login
      end

    end

  end

end
