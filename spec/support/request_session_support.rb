# frozen_string_literal: true

module RequestSessionSupport
  # Sets the encrypted `session_token` cookie for `user_session` on the
  # integration session so route constraints (which read the cookie jar before
  # any controller runs) and `SessionsHelper#find_current_session` both see it.
  def set_session_cookie(user_session)
    jar = ActionDispatch::Request.new(Rails.application.env_config.dup).cookie_jar
    jar.encrypted[:session_token] = user_session.session_token
    cookies[:session_token] = jar[:session_token]
  end
end

RSpec.configure do |config|
  config.include RequestSessionSupport, type: :request
end
