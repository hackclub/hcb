# frozen_string_literal: true

class LoginsController < ApplicationController
  PASSKEY_CHALLENGE_LIMIT = 5

  skip_before_action :signed_in_user, except: [:reauthenticate]
  skip_verify_authorized
  before_action :set_login, except: [:new, :create, :reauthenticate, :passkey_options, :passkey]
  before_action :set_user, except: [:new, :create, :reauthenticate, :passkey_options, :passkey]
  invisible_captcha only: [:create, :complete], honeypot: :remember_me

  layout ->{ @login&.for_application? ? "apply" : "login" }

  after_action only: [:new] do
    # Allow indexing login page
    response.delete_header("X-Robots-Tag")
  end

  # view to log in
  def new
    render "users/logout" if current_user

    referral_link_id = Referral::Link.find_by(slug: params[:referral])&.slug if params[:referral].present?
    @login = Login.new(state: { return_to: url_from(params[:return_to]), purpose: params[:purpose] }, referral_link_id:)

    @prefill_email = params[:email].presence || current_user(allow_unverified: true)&.email.presence
    @signup = params[:signup] == "true"
  end

  # when you submit your email
  def create
    referral_link = Referral::Link.find_by(slug: login_params[:referral_link_id]) if login_params[:referral_link_id].present?
    @login = Login.new(**login_params, referral_link:)

    @user = User.create_with(creation_method: @login.for_application? ? :application_form : :login).find_or_create_by!(email: params[:email].to_s)

    if Rails.cache.increment("login:#{@user.id}", 1, expires_in: 1.hour).to_i > 10
      flash[:error] = "You're creating too many logins. Please try again later."
      return redirect_to auth_users_path
    end

    transfer_referral_attributions(@user)

    @login.user = @user
    @login.save!

    cookies.signed["browser_token_#{@login.hashid}"] = { value: @login.browser_token, expires: Login::EXPIRATION.from_now }

    continue_login(preference: login_preference || :email)
  rescue ActiveRecord::RecordInvalid => e
    flash[:error] = e.record.errors.full_messages.to_sentence
    return redirect_to auth_users_path
  rescue => e
    flash[:error] = e.message
    return redirect_to auth_users_path
  end

  def passkey_options
    options = WebAuthn::Credential.options_for_get(user_verification: "preferred")

    # #passkey only accepts a challenge it can find here. If the cache is down,
    # say so now instead of after someone has used their passkey.
    unless Rails.cache.write(passkey_challenge_cache_key(options.challenge), true, expires_in: Login::EXPIRATION)
      return head :service_unavailable
    end

    challenges = passkey_challenges.last(PASSKEY_CHALLENGE_LIMIT - 1) << [options.challenge, Time.now.to_i]
    cookies.encrypted[:passkey_challenges] = { value: challenges, expires: Login::EXPIRATION, httponly: true }

    render json: options
  end

  def passkey
    flash.clear

    # Until a request answers a challenge we issued, it isn't an attempt on
    # anyone's account: a stale tab, or something that never loaded our page.
    # Counting those towards the per-IP ban would let them lock out a whole
    # shared network.
    credential, challenge = parse_passkey_credential
    if credential.nil?
      return redirect_to(passkey_retry_path, flash: { error: "We couldn't sign you in with that passkey. Please try again." })
    end

    challenges = passkey_challenges
    issued_in_cookie = challenges.any? { |issued, _| issued == challenge }
    if issued_in_cookie
      cookies.encrypted[:passkey_challenges] = { value: challenges.reject { |issued, _| issued == challenge }, expires: Login::EXPIRATION, httponly: true }
    end

    unless issued_in_cookie && consume_passkey_challenge?(challenge)
      return redirect_to(passkey_retry_path, flash: { error: "Your passkey sign-in expired. Please try again." })
    end

    stored_credential = WebauthnCredential.includes(:user).find_by(webauthn_id: credential.id) if credential.user_handle.present?
    user = stored_credential&.user
    if user.nil? || user.webauthn_id != credential.user_handle
      record_failed_completion
      return redirect_to(passkey_retry_path, flash: { error: "That passkey isn't linked to an HCB account. Try signing in with your email instead." })
    end

    @referral_link = Referral::Link.find_by(slug: login_params[:referral_link_id]) if login_params[:referral_link_id].present?
    @login = user.logins.new(**login_params, referral_link: @referral_link)
    set_user

    service = ProcessLoginService.new(login: @login, ip_address: request.remote_ip, user_agent: request.user_agent)

    unless service.process_webauthn(raw_credential: params[:credential], challenge:)
      record_failed_completion
      return redirect_to(passkey_retry_path, flash: { error: service.errors.full_messages.to_sentence })
    end

    transfer_referral_attributions(@user)
    cookies.signed["browser_token_#{@login.hashid}"] = { value: @login.browser_token, expires: Login::EXPIRATION.from_now }

    finish_login
  end

  # get page to choose preference
  def choose_login_preference
    return redirect_to auth_users_path if @email.nil?

    if @login.available_factors.none?
      Rails.error.unexpected("[Login] Login ran out of available factors. This should never be possible.")
      flash[:error] = "Something went wrong. Please try again or contact HCB for support."
      return redirect_to auth_users_path
    end

    session.delete :login_preference
  end

  # post to set preference
  def set_login_preference
    continue_login(preference: params[:login_preference]&.to_sym)
  end

  # post to request email login code
  def email
    resp = LoginCodeService::Request.new(email: @email, ip_address: request.remote_ip, user_agent: request.user_agent).run

    if resp[:error].present?
      flash[:error] = resp[:error]
      return redirect_to auth_users_path
    end

    render status: :unprocessable_content
  end

  # post to request sms login code
  def sms
    # The UI only offers SMS for verified numbers; `continue_login` never
    # routes here otherwise. A request for an unverified number is a script
    # POSTing directly, spending a Twilio message on a number nobody has
    # proven they hold.
    unless @login.sms_available?
      flash[:error] = "SMS login isn't available for this account."
      return redirect_to auth_users_path
    end

    resp = LoginCodeService::Request.new(email: @email, sms: true, ip_address: request.remote_ip, user_agent: request.user_agent).run

    if resp[:error].present?
      flash[:error] = resp[:error]
      return redirect_to auth_users_path
    end

    render status: :unprocessable_content
  end

  # get to see totp page
  def totp
    render status: :unprocessable_content
  end

  def complete
    # Clear the flash - this prevents the error message showing up after an unsuccessful -> successful login
    flash.clear

    service = ProcessLoginService.new(login: @login, ip_address: request.remote_ip, user_agent: request.user_agent)

    case params[:method]
    when "webauthn"
      ok = service.process_webauthn(
        raw_credential: params[:credential],
        challenge: session.delete(:webauthn_challenge)
      )

      unless ok
        record_failed_completion
        redirect_to(auth_users_path, flash: { error: service.errors.full_messages.to_sentence })
        return
      end
    when "sms"
      ok = service.process_login_code(
        code: params[:login_code],
        sms: true
      )

      unless ok
        record_failed_completion
        flash.now[:error] = service.errors.full_messages.to_sentence
        render(:sms, status: :unprocessable_content)
        return
      end
    when "email"
      ok = service.process_login_code(
        code: params[:login_code],
        sms: false
      )

      unless ok
        record_failed_completion
        flash.now[:error] = service.errors.full_messages.to_sentence
        render(:email, status: :unprocessable_content)
        return
      end
    when "totp"
      ok = service.process_totp(code: params[:code])

      unless ok
        record_failed_completion
        redirect_to(totp_login_path(@login), flash: { error: "Invalid TOTP code, please try again." })
        return
      end
    when "backup_code"
      ok = service.process_backup_code(code: params[:backup_code])

      unless ok
        record_failed_completion
        redirect_to(backup_code_login_path(@login), flash: { error: service.errors.full_messages.to_sentence })
        return
      end
    end

    finish_login
  end

  def reauthenticate
    return unless enforce_sudo_mode

    redirect_to(url_from(params[:return_to]) || root_path)
  end

  private

  def finish_login
    # Only create a user session if authentication factors are met AND this login
    # has not created a user session before
    @login.with_lock do
      if @login.complete? && @login.user_session.nil?
        @login.user.update(verified: true) unless @login.user.verified?
        sign_out
        @login.update(user_session: create_session(user: @login.user, verified: true, fingerprint_info:))
      end
    end

    if @login.complete? && @login.user_session.present?
      session.delete(:login_project)

      if @login.for_first?
        raffle = @login.state["raffle"]
        affiliations_attributes = @login.state.dig("user_params", "affiliations_attributes")
        Raffle.find_or_create_by!(user: @login.user, program: raffle) if raffle.present?
        @login.user.update!(affiliations_attributes:) if affiliations_attributes.present?
        redirect_to first_index_path
      elsif @referral_link.present?
        redirect_to referral_link_path(@referral_link)
      elsif (@user.full_name.blank? || @user.phone_number.blank?) && !@login.for_application?
        redirect_to edit_user_path(@user.slug, return_to: @login.return_to)
      elsif @login.authenticated_with_backup_code && @user.backup_codes.active.empty?
        redirect_to security_user_path(@user), flash: { warning: "You've just used your last backup code, and we recommend generating more." }
      else
        return_path = url_from(@login.return_to)
        if return_path.present?
          begin
            route = Rails.application.routes.recognize_path(return_path)
            return_path = root_path if route[:controller] == "logins"
          rescue ActionController::RoutingError, NoMethodError
            # `recognize_path` builds a synthetic request that bypasses the
            # normal middleware stack, so routes guarded by constraints that
            # depend on middleware-populated request state (e.g. cookie
            # decryption keys) can raise here. Fall back to root_path.
            return_path = root_path
          end
        end

        if @user.only_draft_application? && return_path.blank?
          redirect_to application_path(@user.applications.first)
        else
          redirect_to(return_path || root_path)
        end
      end
    else
      continue_login
    end
  rescue SessionsHelper::AccountLockedError => e
    redirect_to(auth_users_path, flash: { error: e.message })
  end

  def continue_login(preference: login_preference)
    if @login.sms_available? && preference == :sms
      redirect_to sms_login_path(@login), status: :temporary_redirect
    elsif @login.email_available? && preference == :email
      redirect_to email_login_path(@login), status: :temporary_redirect
    elsif @login.totp_available? && preference == :totp
      redirect_to totp_login_path(@login), status: :temporary_redirect
    elsif @login.webauthn_available? && preference == :webauthn
      redirect_to security_key_login_path(@login), status: :temporary_redirect
    else
      redirect_to choose_login_preference_login_path(@login)
    end
  end

  def login_params
    params.permit(login: [:return_to, :purpose, :referral_link_id])[:login] || {}
  end

  def parse_passkey_credential
    credential = WebAuthn::Credential.from_get(JSON.parse(params[:credential].to_s))
    # #passkey looks the key up by this; a hash or array would change the query's meaning
    return unless credential.id.is_a?(String)

    [credential, WebAuthn.standard_encoder.encode(credential.response.client_data.challenge)]
  rescue # the gem raises NoMethodError and TypeError, not WebAuthn::Error, on a malformed credential
    nil
  end

  # Back to the sign-in page the passkey was used on: the same destination,
  # purpose (the application form's sign-in looks different) and referral.
  def passkey_retry_path
    auth_users_path({ return_to: login_params[:return_to], purpose: login_params[:purpose], referral: login_params[:referral_link_id] }.compact_blank)
  end

  def passkey_challenges
    Array(cookies.encrypted[:passkey_challenges]).select { |_, issued_at| issued_at.to_i > Login::EXPIRATION.ago.to_i }
  end

  def passkey_challenge_cache_key(challenge)
    "passkey_challenge:#{Digest::SHA256.hexdigest(challenge)}"
  end

  def consume_passkey_challenge?(challenge)
    # Development (without `rails dev:cache`) and test default to NullStore,
    # which discards writes so `delete` always returns false. Everywhere a real
    # cache store is configured (Redis in production/staging, or MemoryStore in
    # specs), require an atomic server-side delete so replaying the original
    # cookie header or sending concurrent POSTs cannot reuse a challenge, and
    # cache eviction or unavailability fails closed.
    return true if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    Rails.cache.delete(passkey_challenge_cache_key(challenge)) == true
  end

  # An anonymous visitor only has a session if they arrived via a referral
  # link (see Referral::LinksController#show). No session means no clicks to
  # attribute, so there is nothing to transfer.
  def transfer_referral_attributions(user)
    current_session&.referral_attributions&.each do |attribution|
      attribution.update!(user:)
    end
  end

  def login_preference
    return @user.preferred_login_methods.first unless @login.present?

    authentication_factors = @login.authentication_factors&.filter_map { |key, value| key.to_sym if value } || []

    (@user.preferred_login_methods - authentication_factors & @login.available_factors).first
  end

  def set_login
    begin
      # Only from the path: the throttles in config/initializers/rack_attack.rb can't
      # see an id sent to /logins/complete as a param.
      if (hashid = request.path_parameters[:id])
        @login = Login.incomplete.active.initial.find_by_hashid!(hashid)
        @referral_link = @login.referral_link
        @referral_program = @referral_link&.program
        unless valid_browser_token?
          # error! browser token doesn't match the cookie.
          flash[:error] = "This doesn't seem to be the browser who began this login; please ensure cookies are enabled."
          redirect_to auth_users_path
        end
      # The email may not have an account: UsersController#webauthn_options saves it before checking.
      elsif session[:auth_email] && (@login_user = User.find_by_email(session[:auth_email]))
        if Rails.cache.increment("login:#{@login_user.id}", 1, expires_in: 1.hour).to_i > 10
          flash[:error] = "You're creating too many logins. Please try again later."
          return redirect_to auth_users_path
        end

        @login = @login_user.logins.create
        cookies.signed["browser_token_#{@login.hashid}"] = { value: @login.browser_token, expires: Login::EXPIRATION.from_now }
      else
        flash[:error] = "Please try again."
        redirect_to auth_users_path
      end
    rescue ActiveRecord::RecordNotFound
      flash[:error] = "Please start again."
      redirect_to auth_users_path, flash: { error: "Please start again." }
    end
  end

  def set_user
    @user = @login.user
    @email = @login.user.email
  end

  def fingerprint_info
    {
      fingerprint: params[:fingerprint],
      device_info: params[:device_info],
      os_info: params[:os_info],
      timezone: params[:timezone],
      ip: request.remote_ip
    }
  end

  # Counts a failed #complete or #passkey towards the per-IP ban in
  # config/initializers/rack_attack.rb.
  def record_failed_completion
    Rack::Attack::Fail2Ban.filter(Rack::Attack.login_complete_fail2ban_key(request.remote_ip), Rack::Attack::LOGIN_COMPLETE_FAIL2BAN) { true }
  end

  def valid_browser_token?
    return true if Rails.env.test?
    return true unless @login.browser_token
    return false unless cookies.signed["browser_token_#{@login.hashid}"]

    ActiveSupport::SecurityUtils.secure_compare(@login.browser_token, cookies.signed["browser_token_#{@login.hashid}"])
  end

end
