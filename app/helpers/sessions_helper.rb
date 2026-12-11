# frozen_string_literal: true

module SessionsHelper
  SESSION_DURATION_OPTIONS = {
    "15 minutes" => 15.minutes.to_i,
    "1 hour"     => 1.hour.to_i,
    "6 hours"    => 6.hours.to_i,
    "1 day"      => 1.day.to_i,
    "3 days"     => 3.days.to_i,
    "1 week"     => 1.week.to_i,
    "2 weeks"    => 2.weeks.to_i,
  }.freeze

  # For security reasons we severely restrict the duration of impersonated
  # sessions
  IMPERSONATED_SESSION_DURATION = SESSION_DURATION_OPTIONS.fetch("1 hour")

  class AccountLockedError < StandardError; end
  class NoSessionError < StandardError; end

  def impersonate_user(user)
    sign_out
    create_session(user:, verified: user.verified, impersonate: true)
  end

  def unimpersonate_user
    impersonation = current_session
    admin = impersonation.impersonated_by
    sign_out
    # Every new session is logged as "logged into HCB"
    # (User::Session#create_login_activity). The admin didn't log in again, they
    # stopped impersonating, so record that on the ended impersonation session
    # instead: its `user` is the person who was impersonated.
    PublicActivity.without_tracking { create_session(user: admin, verified: true) }
    impersonation.create_activity key: "user_session.unimpersonate", owner: admin, recipient: admin
  end

  # DEPRECATED - begin to start deprecating and ultimately replace with sign_in_and_set_cookie
  def sign_in(user:, fingerprint_info: {}, impersonate: false, webauthn_credential: nil)
    session_token = SecureRandom.urlsafe_base64
    session_duration =
      if impersonate
        IMPERSONATED_SESSION_DURATION
      else
        user.session_validity_preference
      end
    expiration_at = session_duration.seconds.from_now
    cookies.encrypted[:session_token] = { value: session_token, expires: User::Session::MAX_SESSION_DURATION.from_now, httponly: true }
    cookies.encrypted[:signed_user] = user.signed_id(expires_in: 2.months, purpose: :signin_avatar)
    user_session = user.user_sessions.build(
      session_token:,
      fingerprint: fingerprint_info[:fingerprint],
      device_info: fingerprint_info[:device_info],
      os_info: fingerprint_info[:os_info],
      timezone: fingerprint_info[:timezone],
      ip: fingerprint_info[:ip],
      user_agent: request.user_agent,
      webauthn_credential:,
      expiration_at:,
      verified: true
    )

    if impersonate
      user_session.impersonated_by = current_user
    else
      raise(AccountLockedError, "Your HCB account has been locked.") if user.locked?
    end

    user_session.save!
    Current.session = user_session

    user_session
  end

  def create_session(user: nil, verified: false, fingerprint_info: {}, impersonate: false, webauthn_credential: nil)
    session_token = SecureRandom.urlsafe_base64
    session_duration =
      if impersonate
        IMPERSONATED_SESSION_DURATION
      else
        (user || User.new).session_validity_preference
      end
    expiration_at = session_duration.seconds.from_now
    cookies.encrypted[:session_token] = { value: session_token, expires: User::Session::MAX_SESSION_DURATION.from_now, httponly: true }
    cookies.encrypted[:signed_user] = user.signed_id(expires_in: 2.months, purpose: :signin_avatar) if user.present?
    user_session = User::Session.build(
      session_token:,
      fingerprint: fingerprint_info[:fingerprint],
      device_info: fingerprint_info[:device_info],
      os_info: fingerprint_info[:os_info],
      timezone: fingerprint_info[:timezone],
      ip: fingerprint_info[:ip],
      user_agent: request.user_agent,
      webauthn_credential:,
      expiration_at:,
      verified:,
      user:
    )

    if impersonate
      user_session.impersonated_by = current_user
    else
      raise(AccountLockedError, "Your HCB account has been locked.") if user&.locked?
    end

    user_session.save!
    Current.session = user_session

    user_session
  end

  def ensure_created_session
    create_session unless Current.session.present?
  end

  def signed_in?(allow_unverified: false)
    !current_user(allow_unverified:).nil?
  end

  # Shown in place of details only members can see
  def restricted_detail_label
    signed_in? ? "Members only" : "Sign in to view"
  end

  def auditor_signed_in?
    signed_in? && current_user&.auditor?
  end

  def admin_signed_in?
    signed_in? && current_user&.admin?
  end

  # Auditors and admins can flip the activity feed between their own
  # activities and everyone's via MyController#toggle_admin_activities.
  def viewing_all_activities?
    auditor_signed_in? && cookies[:admin_activities] == "everyone"
  end

  def superadmin_signed_in?
    signed_in? &&
      current_user&.superadmin? &&
      !current_session&.impersonated?
  end

  def organizer_signed_in?(event = @event, as: :reader)
    run = ->(inner_event:, inner_as:) do
      next true if auditor_signed_in? && inner_as == :reader
      next true if admin_signed_in? && inner_as == :member
      next false unless signed_in? && inner_event.present?

      required_role_num = OrganizerPosition.roles[inner_as]
      raise ArgumentError, "invalid role #{inner_as}" unless required_role_num.present?

      valid_position = inner_event.ancestor_organizer_positions.find do |op|
        next false unless op.user_id == current_user.id

        role_num = OrganizerPosition.roles[op.role]
        next false unless role_num.present?

        if inner_as.to_s == "member" && op.event_id != inner_event.id
          next op.manager?
        end

        # Allows higher roles to succeed when checking for lower role
        # For example, `organizer_signed_in?(as: :member)` returns true if you're a manager
        role_num >= required_role_num
      end

      valid_position.present?
    end

    # Memoize results based on method arguments
    @organizer_signed_in ||= Hash.new do |h, key|
      h[key] = run.call(**key)
    end
    key = { inner_event: event, inner_as: as }
    @organizer_signed_in[key]
  end

  def current_user(allow_unverified: false)
    if allow_unverified
      @current_unverified_user ||= current_session&.user(allow_unverified: true)
    else
      @current_user ||= current_session&.user
    end
  end

  def blazer_current_user
    @blazer_current_user ||= find_current_session&.user
  end

  def current_session
    Current.session
  end

  # Find a valid session (not expired) using the session token
  # Use current_session unless not running in a subclass of ApplicationController
  def find_current_session
    session_token = cookies.encrypted[:session_token]
    session_token.present? ? User::Session.not_expired.find_by(session_token:) : nil
  end

  def signed_in_user
    unless signed_in?
      if request.fullpath == "/"
        redirect_to auth_users_path(require_reload: true, signup: params[:signup])
      else
        redirect_to auth_users_path(return_to: request.original_url, require_reload: true, signup: params[:signup])
      end
    end
  end

  def signed_in_or_unverified_user
    unless signed_in?(allow_unverified: true)
      if request.fullpath == "/"
        redirect_to auth_users_path(require_reload: true, signup: params[:signup])
      else
        redirect_to auth_users_path(return_to: request.original_url, require_reload: true, signup: params[:signup])
      end
    end
  end

  def signed_in_admin
    unless auditor_signed_in?
      redirect_to auth_users_path(require_reload: true), flash: { error: "You’ll need to sign in as an admin." }
    end
  end

  def sign_out
    current_session&.update(signed_out_at: Time.now, expiration_at: Time.now)

    cookies.delete(:session_token)
    Current.session = nil
  end

  def sign_out_of_all_sessions(user = current_user)
    # Destroy all the sessions except the current session
    user
      &.user_sessions
      &.not_expired
      &.where&.not(id: current_session.id)
      &.update_all(signed_out_at: Time.now, expiration_at: Time.now)
  end

  # Called from explicit sign-out actions (not #sign_out itself, which also runs
  # during login and impersonation) so the next page clears the remembered
  # organizations. An expired session never sets this, so they're kept.
  #
  # This is its own cookie rather than part of `session`: a request that was
  # already running when the user signed out would write its stale copy of the
  # session back and drop the flag.
  #
  # If the page after sign-out has no nav (like the sign-in page), the cookie
  # waits for the next page that does. That's fine: clearing runs before the new
  # list is written, so signing straight back in still ends with the right list.
  def forget_remembered_organizations!
    cookies[:forget_remembered_organizations] = { value: "1", httponly: true }
  end

  # Public ids of the transparent organizations (including sub-organizations)
  # the current user can manage. Private organizations are excluded so
  # memberships don't leak via localStorage on shared devices, and impersonated
  # sessions return nil so an admin's list isn't replaced with someone else's.
  #
  # Cached per session so it isn't recomputed on every page; each sign-in gets
  # a fresh list, and membership changes are picked up within the TTL. Stale
  # data only means a missing or extra sign-in prompt, and the list only holds
  # public organizations.
  def remembered_organizer_event_ids
    return if !signed_in? || current_session.impersonated?

    @remembered_organizer_event_ids ||= Rails.cache.fetch(["remembered-organizations", current_session.id], expires_in: 10.minutes) do
      Event.transparent.not_hidden
           .where(id: Event.self_and_descendant_ids(current_user.events.select(:id)))
           .select(:id)
           .map(&:public_id)
    end
  end

  def remembered_organizations_data
    data = { controller: "remembered-organizations" }
    data[:remembered_organizations_clear_value] = true if cookies.delete(:forget_remembered_organizations)

    if (event_ids = remembered_organizer_event_ids)
      data[:remembered_organizations_event_ids_value] = event_ids.to_json
    elsif !signed_in?(allow_unverified: true) && @event&.is_public
      data[:remembered_organizations_current_event_value] = @event.public_id
    end

    data
  end

  # On organization pages, send the user back to where they were once they sign in.
  def sign_in_path_returning_here
    auth_users_path(return_to: (request.original_url if @event && request.get?))
  end

  def sudo_mode?
    current_session&.sudo_mode?
  end

  # Intercepts the request and renders a reauthentication form if the user does
  # not have sudo mode.
  #
  # It can either be used as a `before_action` callback or as part of an action
  # implementation if you only want to require sudo mode in specific cases. In
  # the latter scenario, you _MUST_ check the return value and only proceed if
  # it is `true`.
  #
  # @return [Boolean] whether sudo mode was obtained and the controller action can proceed
  def enforce_sudo_mode
    return true if sudo_mode?

    SudoModeHandler.new(controller_instance: self).call
  end
end
