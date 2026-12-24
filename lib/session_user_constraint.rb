# frozen_string_literal: true

# Base class for route constraints that only match when the request comes from
# a signed-in user whose session passes `allowed?`. Subclasses implement
# `allowed?`, which receives the unexpired User::Session.
# See routes.rb for usage.
class SessionUserConstraint
  def self.matches?(request)
    session_token = request.cookie_jar.encrypted[:session_token]

    return false unless session_token.present?

    user_session = User::Session.not_expired.find_by(session_token:)
    return false unless user_session&.user

    allowed?(user_session)
  rescue NoMethodError
    # `request.cookie_jar` can be backed by a request that never went through
    # the ActionDispatch::Cookies middleware (e.g. a synthetic request built by
    # `ActionDispatch::Routing::RouteSet#recognize_path`), in which case
    # `request.key_generator` is nil and cookie decryption blows up. Fail
    # closed (deny access) rather than raising a 500.
    false
  end

  def self.allowed?(user_session)
    raise NotImplementedError, "#{name} must implement .allowed?"
  end

end
