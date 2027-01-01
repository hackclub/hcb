# frozen_string_literal: true

class ApplicationController < ActionController::Base
  # set Current.session - this should come first as
  # a large portion of the code below this depends on this
  before_action do
    Current.session = find_current_session
  end

  # Rails falls back to every registered template format when the requested
  # extension is unknown, so `/feed.atom~` (or `/anything.html~`) renders the
  # real page with a 200 and scanners report it as a leftover backup file.
  # Treat an unrecognised extension as a missing page. Limited to GET/HEAD:
  # a few non-GET routes (e.g. donation tier deletes) abuse the format slot
  # for an ID.
  before_action :reject_unknown_format, if: -> { request.get? || request.head? }

  include Authorization
  include SessionsHelper
  include ToursHelper
  include PublicActivity::StoreController
  include SetGovernanceRequestContext
  include ThemeDetection

  # Policies see the signed-in User::Session as user_session (`session` is
  # Rails's cookie session). v4 controllers have none to pass.
  authorize :user_session, through: :current_session

  protect_from_forgery

  # Ensure users are signed in. Create one-off exceptions to this on routes
  # that you want to be unauthenticated with skip_before_action.
  before_action :signed_in_user

  # Track papertrail edits to specific users
  before_action :set_paper_trail_whodunnit
  # PaperTrail registers this callback before `Current.session` is set above;
  # re-registering moves it here so `info_for_paper_trail` can read the session.
  before_action :set_paper_trail_controller_info

  # Redirect users to the onboarding page if they haven't completed it yet
  before_action :redirect_to_onboarding

  # update the current session's last_seen_at
  before_action { Current.session&.update_session_timestamps }

  before_action :attach_appsignal_tags
  before_action :set_posthog_state_header
  after_action :set_posthog_admin_route_header

  before_action do
    # Disallow indexing and following
    response.set_header("X-Robots-Tag", "none")
  end

  before_action do
    # Disallow all external redirects
    # https://hackclub.slack.com/archives/C047Y01MHJQ/p1743530368138499
    params[:return_to] = url_from(params[:return_to]) if params[:return_to]
  end

  # Enable Rack::MiniProfiler for auditors
  before_action do
    # Not allowed_to?, which would keep this user for the rest of a request that signs someone in.
    if Authz.for(current_user).allowed_to?(:use_mini_profiler?, :staff)
      Rack::MiniProfiler.authorize_request
    end
  end

  before_action do
    unless signed_in?
      @hide_seasonal_decorations = true
    end
  end

  # Every action must check a policy or skip_verify_authorized!.
  after_action :verify_authorized, unless: -> { controller_path.starts_with?("doorkeeper/") || controller_path.starts_with?("audits1984/") }

  rescue_from Authz::NotAuthorized, with: :user_not_authorized

  # Refusals in a controller that calls `refuse_with_not_found` answer like a
  # missing record, for signed-in users this flag is on for.
  REFUSAL_NOT_FOUND_FLAG = :authz_refusal_not_found_2026_12_16

  class_attribute :refusal_not_found_actions, instance_accessor: false, default: nil

  # `refuse_with_not_found`, or with `only:`/`except:` for some actions.
  # Subclasses inherit it.
  def self.refuse_with_not_found(only: nil, except: nil)
    self.refusal_not_found_actions = { only: only && Array(only).map(&:to_s), except: Array(except).map(&:to_s) }
  end

  rescue_from ActionView::MissingTemplate, with: :not_found

  rescue_from Rack::Timeout::RequestTimeoutException do |exception|
    # Rack::Timeout raises wherever the request happens to be, which can be
    # after a response has already been rendered or after another `respond_to`
    # has negotiated a format. Calling `respond_to` again in that case raises
    # `ActionController::RespondToMismatchError`, masking the actual timeout.
    raise exception if performed? || response.media_type.present?

    respond_to do |format|
      format.html { render "errors/timeout" }
      format.all { render plain: "This request timed out, sorry." }
    end
  end

  def hide_footer
    @hide_footer = true
  end

  # @msw: this handles a bug caused by CSRF changes between Rails 6 -> 6.1. If
  # users signed into a session when Rails 6 was running, and then try to load a
  # page once Rails 6.1 is running, they'll get caught. See:
  # https://github.com/rails/rails/pull/41797
  # https://dev.to/nuttapon/handle-csrf-issue-when-upgrade-rails-from-5-to-6-1edp
  rescue_from ArgumentError do |exception|
    if request.format.html? && exception.message == "invalid base64"
      request.reset_session # reset your old existing session.
      redirect_to auth_users_path(require_reload: true) # your login page.
    else
      raise(exception)
    end
  end

  # Fallback for bad redirects that do not have allow_other_host set to true
  # https://blog.saeloun.com/2022/02/08/rails-7-raise-unsafe-redirect-error.html#after
  rescue_from ActionController::Redirecting::UnsafeRedirectError do |exception|
    if Rails.env.development?
      raise
    else
      Rails.error.report(exception)
      redirect_to root_path
    end
  end

  def render_pdf(filename, template: "#{controller_path}/#{action_name}", fit_to_one_page: false)
    html = render_to_string(template:, formats: :pdf, layout: false)
    send_data CloudflareBrowserRun.pdf(html, fit_to_one_page:), filename: "#{filename}.pdf", type: :pdf, disposition: :inline
  end

  # Called by the audits1984 engine (mounted at /console) to authenticate auditors.
  def find_current_auditor
    current_user if allowed_to?(:audit_console_sessions?, :staff)
  end

  def safe_per(default, max: 200)
    (params[:per] || default).to_i.clamp(1, max)
  end
  helper_method :safe_per

  private

  def redirect_to_onboarding
    if current_user&.onboarding?
      redirect_to my_settings_path
    end
  end

  def user_not_authorized
    return refuse_as_not_found if refuse_with_not_found?

    flash[:error] = "You are not authorized to perform this action."
    if current_user || !request.get?
      redirect_back_or_to root_path
    else
      redirect_to auth_users_path(return_to: request.url, require_reload: true)
    end
  end

  # Signed-out visitors still go to log in.
  def refuse_with_not_found?
    actions = self.class.refusal_not_found_actions
    return false if actions.nil? || current_user.nil?
    return false if actions[:only]&.exclude?(action_name) || actions[:except].include?(action_name)

    Flipper.enabled?(REFUSAL_NOT_FOUND_FLAG, current_user)
  end

  # Answers exactly as a missing record would here. AppSignal ignores
  # RecordNotFound, so these are counted separately.
  def refuse_as_not_found
    if defined?(Appsignal) && Appsignal.active?
      Appsignal.increment_counter("authz_refusal_not_found", 1, controller: controller_path, action: action_name)
    end

    not_found = ActiveRecord::RecordNotFound.new("Not Found")
    rescue_with_handler(not_found) || raise(not_found)
  end

  def info_for_paper_trail
    {
      impersonated_by_id: current_session&.impersonated_by_id,
      user_session_id: current_session&.id
    }
  end

  def not_found
    raise ActionController::RoutingError.new("Not Found")
  end

  def reject_unknown_format
    not_found if params[:format].present? && Mime[params[:format]].nil?
  end

  # Streams `body` (a String or an Enumerator yielding chunks) to the client as
  # a file. Unlike `send_data`, the body is not buffered, so large exports
  # start downloading right away.
  def stream_file(body, filename:, type:, disposition: "attachment")
    headers["Content-Type"] = type
    headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(disposition:, filename:)
    headers["X-Accel-Buffering"] = "no"
    headers["Cache-Control"] ||= "no-cache"
    headers.delete("Content-Length")

    response.status = 200
    self.response_body = body
  end

  def confetti!(emojis: nil)
    flash[:confetti] = true
    flash[:confetti_emojis] = emojis.join(",") if emojis
  end

  def attach_appsignal_tags
    return unless defined?(Appsignal) && Appsignal.active?

    error_reference = ErrorReference.from_request_id(request.uuid)
    user_id = current_user(allow_unverified: true)&.id
    session_id = Current.session&.id
    ip_address = request.remote_ip
    user_agent = request.user_agent
    referrer = request.parameter_filter.filter_param("referrer", request.referrer)
    unverified_user = Current.session&.unverified?

    Appsignal.add_tags(error_reference:, user_id:, session_id:, ip_address:, user_agent:, referrer:, unverified_user:)
    Appsignal.tag_request(user_id:, session_id:, ip_address:, user_agent:, referrer:, unverified_user:)
  end

  def posthog_tracking_active?
    PosthogService.enabled? &&
      !@disable_posthog &&
      !current_session&.impersonated? &&
      (current_user&.sessions_reported || @force_posthog.present?) &&
      current_user&.sessions_reported != false
  end
  helper_method :posthog_tracking_active?

  def posthog_tracking_state_token
    return "off" unless posthog_tracking_active?
    return "user:#{current_user.public_id}" if current_user

    "anon"
  end
  helper_method :posthog_tracking_state_token

  def posthog_admin_tracking_active?
    posthog_tracking_active? && current_user&.auditor?
  end

  def posthog_viewer_role
    return "anonymous" unless current_user
    return "admin" if current_user.admin?
    return "auditor" if current_user.auditor?

    if @event&.persisted?
      return "manager" if Authz::Membership.role_at_least?(current_user, @event, :manager)
      return "member" if Authz::Membership.role_at_least?(current_user, @event, :member)
      return "reader" if Authz::Membership.role_at_least?(current_user, @event, :reader)
    end

    "user"
  end

  def posthog_route_context
    return unless posthog_tracking_active?

    {
      controller: controller_path,
      action: action_name,
      method: request.request_method,
      route: request.route_uri_pattern.to_s.sub(/\(\.:format\)\z/, ""),
      org_id: (@event.public_id if @event&.persisted?),
      viewer_role: posthog_viewer_role,
    }.compact
  end
  helper_method :posthog_route_context

  def set_posthog_state_header
    return unless PosthogService.enabled?

    if response.cache_control[:public]
      response.delete_header("X-HCB-PostHog-State")
      response.delete_header("X-HCB-Prefetch")
      response.delete_header("X-HCB-Route")
      return
    end

    response.set_header("X-HCB-PostHog-State", posthog_tracking_state_token)
    if request.headers["X-Sec-Purpose"] == "prefetch" || request.headers["Sec-Purpose"].to_s.include?("prefetch")
      response.set_header("X-HCB-Prefetch", "1")
    end
  end

  def consume_posthog_admin_action
    return unless posthog_admin_tracking_active? && !turbo_frame_request?

    stored = session[:_posthog_admin_action]
    return unless stored.is_a?(Hash)

    if stored["actor_id"] != current_user.public_id ||
       (stored["expires_at"].present? && stored["expires_at"].to_i < Time.current.to_i)
      session.delete(:_posthog_admin_action)
      return
    end

    return if stored["redirect_path"].present? && stored["redirect_path"] != request.path

    session.delete(:_posthog_admin_action)
    stored.except("actor_id", "redirect_path", "expires_at")
  end
  helper_method :consume_posthog_admin_action

  def set_posthog_admin_route_header
    set_posthog_state_header
    return if response.cache_control[:public]

    unless posthog_admin_tracking_active?
      session.delete(:_posthog_admin_action)
      return
    end

    context = posthog_route_context
    return unless context

    response.set_header("X-HCB-Route", context.to_json)

    if response.redirection? && !request.get? && !request.head? && !turbo_frame_request?
      redirect_path = begin
        URI.parse(response.location).path if response.location.present?
      rescue URI::InvalidURIError
        nil
      end
      session[:_posthog_admin_action] = context.stringify_keys.merge(
        "id"            => SecureRandom.uuid,
        "actor_id"      => current_user.public_id,
        "redirect_path" => redirect_path,
        "expires_at"    => 30.seconds.from_now.to_i
      ).compact
    end
  end

end
