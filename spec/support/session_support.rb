# frozen_string_literal: true

module SessionSupport
  # Implements just enough of the logic in `SessionHelper#create_session` to make it
  # easier to make authenticated requests in controller tests.
  #
  # @param user [User]
  # @return [User::Session]
  def create_session(user, verified:)
    expiration_at = user.session_validity_preference.seconds.from_now

    required_factor_count = user.use_two_factor_authentication ? 2 : 1
    login = build(:login, user:)
    factors = login.available_factors.take(required_factor_count)

    if factors.size < required_factor_count
      raise(ArgumentError, "user #{user.id} has 2fa enabled despite having only a single available factor")
    end

    login.assign_attributes(factors.to_h { |factor| [:"authenticated_with_#{factor}", true] })
    login.save!

    user_session = create(:user_session, user:, expiration_at:, verified:)
    login.update!(user_session:)

    cookies.encrypted[:session_token] = {
      value: user_session.session_token,
      expires: User::Session::MAX_SESSION_DURATION.from_now,
      httponly: true,
      secure: true,
    }

    user_session
  end

  # Mimics the logic in `SessionHelper#current_session` so the active
  # `User::Session` record can easily be retrieved in tests.
  #
  # @return [User::Session]
  # @raise [ActiveRecord::RecordNotFound]
  def current_session!
    session_token = cookies.encrypted[:session_token]
    User::Session.find_by!(session_token:)
  end

  # Login codes are stored hashed, so the plaintext is only available from the
  # email that delivered it.
  #
  # @return [String] e.g. "123-456"
  def last_emailed_login_code
    mail = ActionMailer::Base.deliveries.reverse.find { |m| m.subject&.start_with?("HCB Login Code: ") }
    raise "no login code email was sent" if mail.nil?

    mail.subject.delete_prefix("HCB Login Code: ")
  end
end
