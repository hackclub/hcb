# frozen_string_literal: true

class UsersController < ApplicationController
  include TurnstileProtection
  include Admin::SidebarShell

  # A user's admin settings and the admin details frames on it.
  admin_sidebar_shell only: [
    :edit_admin, :admin_details, :admin_details_ach_transfers, :admin_details_check_deposits,
    :admin_details_disbursements, :admin_details_emails, :admin_details_emburse_cards, :admin_details_increase_checks,
    :admin_details_invoices, :admin_details_lob_checks, :admin_details_missing_receipts, :admin_details_payments,
    :admin_details_reimbursement_reports, :admin_details_stripe_cards, :admin_details_stripe_transactions
  ]

  # Sends a Twilio Verify message to whatever phone number the user typed in —
  # the surface spam signups abused to run up our Twilio bill. The token comes
  # from the widget in the "Verify phone number" modal.
  turnstile_protect only: [:start_sms_auth_verification], action: TurnstileService::SMS_VERIFICATION_ACTION

  # `unimpersonate` is gated by its own `current_session&.impersonated?` guard,
  # and must remain reachable from impersonated sessions whose `verified` flag
  # mirrors an unverified target — otherwise the admin is locked out.
  skip_before_action :signed_in_user, only: [:webauthn_options, :unimpersonate]
  skip_before_action :redirect_to_onboarding, only: [:edit, :update, :logout, :unimpersonate]
  skip_verify_authorized only: [:show,
                                :revoke_oauth_application,
                                :edit_address,
                                :edit_payout,
                                :impersonate,
                                :delete_profile_picture,
                                :webauthn_options,
                                :logout,
                                :unimpersonate,
                                :receipt_report,
                                :edit_featurepreviews,
                                :edit_security,
                                :edit_notifications,
                                :edit_admin,
                                :complete_sms_auth_verification,
                                :start_sms_auth_verification]
  before_action :set_shown_private_feature_previews, only: [:edit, :edit_featurepreviews, :edit_security, :edit_admin]
  before_action :set_user, only: [
    :show, :edit, :edit_address, :edit_payout, :edit_tax, :edit_featurepreviews,
    :edit_security, :edit_notifications, :edit_integrations,
    :generate_totp, :enable_totp, :disable_totp,
    :generate_backup_codes, :activate_backup_codes, :disable_backup_codes,
    :edit_admin, :audit_log, :admin_details, :admin_details_ach_transfers, :admin_details_check_deposits,
    :admin_details_disbursements, :admin_details_emails, :admin_details_emburse_cards, :admin_details_increase_checks,
    :admin_details_invoices, :admin_details_lob_checks, :admin_details_missing_receipts, :admin_details_payments,
    :admin_details_reimbursement_reports, :admin_details_stripe_cards, :admin_details_stripe_transactions,
    :suppress_card_locking, :clear_card_locking_suppression, :reset_billing_address
  ]
  before_action :set_legal_entity, only: [:edit_payout, :edit_tax]
  wrap_parameters format: :url_encoded_form

  def show
    redirect_to admin_user_path(@user)
  end

  def impersonate
    authorize! current_user

    user = User.find(params[:id])

    impersonate_user(user)

    redirect_to params[:return_to] || root_path, flash: { info: "You're now impersonating #{user.name}." }
  end

  def unimpersonate
    return redirect_to root_path unless current_session&.impersonated?

    # Resolve the target through `allow_unverified: true` so the flash message
    # works for impersonations of unverified shadow accounts.
    impersonated_user = current_user(allow_unverified: true)

    unimpersonate_user

    redirect_to params[:return_to] || root_path, flash: { info: "Welcome back, 007. You're no longer impersonating #{impersonated_user.name}" }
  end

  def toggle_pretend_is_not_admin
    authorize! current_user
    current_user.update(pretend_is_not_admin: !current_user.pretend_is_not_admin)
    redirect_to params[:return_to] || root_path, flash: { info: "You're an admin again. Behave." }
  end

  def webauthn_options
    return head :not_found if !params[:email]

    session[:auth_email] = params[:email]

    return head :not_found if params[:require_webauthn_preference] == "true" && session[:login_preference] != "webauthn"

    user = User.find_by(email: params[:email])

    return head :not_found if !user || user.webauthn_credentials.empty?

    options = WebAuthn::Credential.options_for_get(
      allow: user.webauthn_credentials.pluck(:webauthn_id),
      user_verification: "discouraged"
    )

    session[:webauthn_challenge] = options.challenge

    render json: options
  end

  def logout
    sign_out
    forget_remembered_organizations!
    redirect_to root_path
  end

  def logout_all
    user = User.friendly.find(params[:id])
    authorize! user
    sign_out_of_all_sessions(user)
    redirect_back_or_to security_user_path(user), flash: { success: "Success" }
  end

  def logout_session
    begin
      session = User::Session.find(params[:id])
      authorize! session.user

      session.update(signed_out_at: Time.now, expiration_at: Time.now)
      flash[:success] = "Logged out of session!"
    rescue ActiveRecord::RecordNotFound => e
      flash[:error] = "Session is not found"
    end
    redirect_back_or_to settings_security_path
  end

  def revoke_oauth_application
    # Found before revoking: `revoke_tokens_and_grants_for` bulk-updates every
    # token for the app, so the activity is logged once here, not per token.
    # An app whose tokens are all revoked already (say, a second click) has
    # nothing left to revoke, so nothing is logged. Expired tokens still count:
    # they can't be used, but revoking them is still the user cutting off the app.
    latest_token = current_user.api_tokens.not_revoked.where(application_id: params[:id]).order(created_at: :desc).first

    Doorkeeper::Application.revoke_tokens_and_grants_for(params[:id], current_user)
    # Cutting off the app matters more than the log entry, so a failure to log
    # is reported rather than raised, and never undoes the revoke.
    Rails.error.handle { latest_token&.create_revoked_activity(owner: current_user) }

    redirect_back_or_to security_user_path(current_user)
  end

  def make_oauth_authorization_eternal
    token = ApiToken.find(params[:id])
    authorize! token, to: :make_eternal?

    if token.update(expires_in: nil)
      token.create_made_eternal_activity(owner: current_user)
      flash[:success] = "Authorization made eternal."
    else
      flash[:error] = "Failed to make authorization eternal."
    end
    redirect_back_or_to security_user_path(token.user)
  end

  def receipt_report
    ReceiptReport::SendJob.perform_later(current_user.id)
    flash[:success] = "Receipt report generating. Check #{current_user.email}"
    redirect_to settings_previews_path
  end

  def edit
    set_onboarding
    authorize! @user
  end

  def edit_address
    @states = ISO3166::Country.new("US").subdivisions.values.map { |s| [s.translations["en"], s.code] }
    redirect_to edit_user_path(@user) unless @user.stripe_cardholder
    authorize! @user
  end

  def reset_billing_address
    authorize! @user

    begin
      @user.stripe_cardholder&.reset_billing_address_to_default!
      flash[:success] = "Reset your billing address to HCB's default address."
    rescue ActiveRecord::RecordInvalid => e
      flash[:error] = e.record&.errors&.first&.full_message || "Couldn't reset your billing address."
    end

    redirect_back_or_to address_user_path(@user)
  end

  def edit_payout
    authorize! @user
  end

  def edit_tax
    authorize! @user

    @completed_tax_form = @legal_entity.latest_completed_tax_form
  end

  def edit_featurepreviews
    authorize! @user
  end

  def edit_security
    @sessions = allowed_to?(:view_impersonated_sessions?, @user) ? @user.user_sessions : @user.user_sessions.not_impersonated
    @sessions = @sessions.not_expired
    oauth_tokens_by_app = @user.api_tokens
                               .where.not(application_id: nil)
                               .accessible
                               .includes(:application)
                               .order(created_at: :desc)
                               .group_by(&:application)
    oauth_authorizations = oauth_tokens_by_app.map do |app, tokens|
      OpenStruct.new(
        application: app,
        created_at: tokens.max_by(&:created_at).created_at,
        first_authorized_at: tokens.min_by(&:created_at).created_at,
        authorization_count: tokens.size,
        tokens: tokens,
      )
    end
    @all_sessions = (@sessions + oauth_authorizations).sort_by { |s| s.created_at }.reverse!

    @expired_sessions = @user
                        .user_sessions
                        .recently_expired_within(1.week.ago)
                        .not_impersonated
                        .order(created_at: :desc)
                        .load

    @last_reauthenticated_at = Login.complete.reauthentication
                                    .where(user_session_id: @sessions.map(&:id) + @expired_sessions.map(&:id))
                                    .group(:user_session_id)
                                    .maximum(:created_at)

    authorize! @user
  end

  # Their defaults, or with `event_id`, their settings for one organization
  def edit_notifications
    authorize! @user

    @events = @user.events.not_hidden.with_attached_logo.order("LOWER(events.name)")

    if params[:event_id].present?
      @event = @events.find_by(slug: params[:event_id])
      # Emails link here for the organization they're about, including for
      # people who aren't (or are no longer) on its team.
      return redirect_to(@user == current_user ? settings_notifications_path : notifications_user_path(@user)) if @event.nil?
    end

    @preferences = Notification::Preferences.new([@user], events: :all)
  end

  def edit_integrations
    authorize! @user
  end

  def generate_totp
    authorize! @user
    @user.totp&.mark_expired!
    @user.unverified_totp&.destroy!
    @totp = @user.create_unverified_totp
  end

  def enable_totp
    authorize! @user
    @totp = @user.unverified_totp
    if @totp.may_mark_verified? && @totp.verify(params[:code], drift_behind: 15, after: @user.totp&.last_used_at)
      @user.totp&.mark_expired!
      @totp.mark_verified!
      redirect_to security_user_path(@user), flash: { success: "Your time-based OTP has been successfully configured." }
    else
      @invalid = true
      render :generate_totp
    end
  end

  def disable_totp
    authorize! @user
    @user.totp&.mark_expired!
    redirect_to security_user_path(@user)
  end

  def generate_backup_codes
    authorize! @user
    @previewed_backup_codes = @user.generate_backup_codes!
  end

  def activate_backup_codes
    authorize! @user
    @user.activate_backup_codes!
    redirect_back_or_to security_user_path(@user)
  end

  def disable_backup_codes
    authorize! @user
    @user.disable_backup_codes!
    redirect_back_or_to security_user_path(@user)
  end

  def edit_admin
    authorize! @user

    @limit = Governance::Admin::Transfer::Limit.find_by(user_id: @user.id)
    # The redesign shows permissions beside the settings, rather than in the details frame.
    @permissions_overview = User::PermissionsOverview.new(user: @user) if admin_sidebar_shell?

    # Admin tables open this in a popover, which only needs its frame.
    render layout: false if admin_sidebar_shell? && turbo_frame_request?
  end

  def audit_log
    authorize! @user
  end

  def admin_details
    authorize! @user

    @permissions_overview = User::PermissionsOverview.new(user: @user)
    @applications = @user.applications.not_archived
  end

  def admin_details_ach_transfers
    authorize! @user

    @ach_transfers = @user.ach_transfers.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_check_deposits
    authorize! @user

    @check_deposits = @user.check_deposits.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_disbursements
    authorize! @user

    @disbursements = @user.disbursements.order(created_at: :desc).includes([:destination_event]).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_emails
    authorize! @user

    @messages = @user.messages.order(sent_at: :desc, id: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_emburse_cards
    authorize! @user

    @emburse_cards = @user.emburse_cards.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_increase_checks
    authorize! @user

    @increase_checks = @user.increase_checks.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_invoices
    authorize! @user

    @invoices = @user.invoices.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_lob_checks
    authorize! @user

    @lob_checks = @user.checks.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_missing_receipts
    authorize! @user

    # What the ledger row renders (see ledger/_item and MyController#inbox)
    @items = @user.card_charges_missing_receipt
                  .order(datetime: :desc)
                  .preload(:linked_object, :tags, :hcb_code, primary_ledger: [:event, { card_grant: :event }])
                  .page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_payments
    authorize! @user

    @payments = @user.payments_received
                     .order(created_at: :desc)
                     .includes(:event)
                     .page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_reimbursement_reports
    authorize! @user

    @reimbursement_reports = @user.reimbursement_reports
                                  .order(created_at: :desc)
                                  .includes([:event, :payout_holding])
                                  .page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_stripe_cards
    authorize! @user

    @stripe_cards = @user.stripe_cards.order(created_at: :desc).page(params[:page] || 1).per(safe_per(10))
  end

  def admin_details_stripe_transactions
    authorize! @user

    # A cardholder's charges span every organization they hold a card for, so
    # this is one of the few queries that legitimately crosses ledgers. The
    # page is auditor-gated (see UserPolicy#admin_details?), and the author
    # filter — which for a CardCharge resolves to the cardholder — bounds the
    # result to this user either way.
    @stripe_transactions = Ledger::Query.new({ author: @user.slug, linked_object_type: "CardCharge" })
                                        .execute(all_ledgers: true)
                                        .page(params[:page] || 1).per(safe_per(10))
  end

  def suppress_card_locking
    authorize! @user

    hours = params.fetch(:hours, 24).to_i.clamp(1, 720)
    @user.update!(card_locking_suppressed_until: hours.hours.from_now)
    User::UpdateCardLockingJob.perform_later(user: @user)

    redirect_back_or_to admin_user_path(@user), flash: { success: "Card locking suppressed for #{hours}h." }
  end

  # Ends a suppression early. The job re-evaluates the lock, so a cardholder
  # whose receipts are still overdue is locked again straight away.
  def clear_card_locking_suppression
    authorize! @user

    @user.update!(card_locking_suppressed_until: nil)
    User::UpdateCardLockingJob.perform_later(user: @user)

    redirect_back_or_to admin_user_path(@user), flash: { success: "Card locking suppression cleared." }
  end

  def update
    return_to = params[:return_to]
    @states = ISO3166::Country.new("US").subdivisions.values.map { |s| [s.translations["en"], s.code] }
    @user = User.friendly.find(params[:id])
    authorize! @user

    @user.assign_attributes(user_params)

    payout_method_type = params.dig(:user, :payout_method_type)

    if @user.use_two_factor_authentication_changed?
      return unless enforce_sudo_mode # rubocop:disable Style/SoleNestedConditional
    end

    if allowed_to?(:change_admin_settings?, @user)
      if @user.auditor? && params[:user][:running_balance_enabled].present?
        enable_running_balance = params[:user][:running_balance_enabled] == "1"
        if @user.running_balance_enabled? != enable_running_balance
          @user.update_attribute(:running_balance_enabled, enable_running_balance)
        end
      end

      locked = params[:user][:locked] == "1"
      if @user.locked? != locked
        if @user == current_user
          flash[:error] = "As much as you might desire to, you cannot lock yourself out."
          return redirect_to admin_user_path(@user)
        elsif @user.admin? && !allowed_to?(:lock_admin_accounts?, @user)
          flash[:error] = "Only superadmins can lock or unlock admins."
          return redirect_to admin_user_path(@user)
        elsif locked && @user.superadmin?
          flash[:error] = "To lock this user, demote them to a regular admin first."
          return redirect_to admin_user_path(@user)
        elsif locked
          @user.lock!
        else
          @user.unlock!
        end
      end
    end

    if params[:user][:email].present? && params[:user][:email] != @user.email
      begin
        email_update = User::EmailUpdate.new(
          user: @user,
          original: @user.email,
          replacement: params[:user][:email],
          updated_by: current_user
        )
        email_update.save!
      rescue
        flash[:error] = email_update.errors.full_messages.to_sentence
        return redirect_back_or_to edit_user_path(@user)
      end
    end

    if @user.phone_number_changed? && @user.phone_number_update_count(since: 24.hours.ago) >= 2 && !allowed_to?(:skip_phone_change_limit?, @user)
      flash[:error] = "You're updating your phone number too quickly. Contact support at hcb@hackclub.com."
      Rails.error.report Errors::TwilioAbuseError.new("User #{@user.id} is updating their phone number too quickly.")
      return redirect_back_or_to edit_user_path(@user)
    end

    if payout_method_type.present?
      @legal_entity = @user.legal_entities.find_by(id: params[:legal_entity_id]) || @user.personal_legal_entity
      session[:legal_entity_id] = @legal_entity.id if params[:legal_entity_id].present?
    end

    payout_update = nil
    saved = ActiveRecord::Base.transaction do
      user_ok = @user.save
      payout_ok = true
      if payout_method_type.present?
        payout_update = LegalEntity::PayoutMethodService::Update.new(
          legal_entity: @legal_entity,
          details_type: payout_method_type,
          details_attrs: payout_method_details_params
        )
        payout_ok = payout_update.run
      end
      raise ActiveRecord::Rollback unless user_ok && payout_ok

      true
    end
    @payout_method = payout_update&.payout_method

    if saved
      confetti! if !@user.seasonal_themes_enabled_before_last_save && @user.seasonal_themes_enabled? # confetti if the user enables seasonal themes

      if @user.full_name_before_last_save.blank?
        flash[:success] = "Profile created!"
        redirect_to(return_to || root_path)
      else
        if @payout_method&.saved_changes? && @user == current_user
          flash[:success] = "Your payout details have been updated. We'll use this information for all payouts going forward."
        elsif email_update&.requested?
          flash[:success] = "We've sent a verification link to your new email (#{params[:user][:email]}) and an authorization link to your old email (#{@user.email}), please click them both to confirm this change."
        else
          flash[:success] = @user == current_user ? "Updated your profile!" : "Updated #{@user.first_name}'s profile!"
        end

        ::StripeCardholderService::Update.new(current_user: @user).run

        redirect_back_or_to edit_user_path(@user)
      end
    else
      set_onboarding

      if @user.stripe_cardholder&.errors&.any?
        flash.now[:error] = @user.stripe_cardholder.errors.first.full_message
        render :edit_address, status: :unprocessable_content
        return
      end

      if payout_update&.error_messages&.any?
        flash.now[:error] = payout_update.error_messages.to_sentence
        @legal_entity ||= @user.personal_legal_entity
        @legal_entities = @user.legal_entities
        render :edit_payout, status: :unprocessable_content
        return
      end

      render :edit, status: :unprocessable_content
    end
  rescue Errors::StripeInvalidNameError => e
    redirect_back_or_to edit_user_path(@user), flash: { error: e.message }
  end

  def delete_profile_picture
    @user = User.friendly.find(params[:user_id])
    authorize! @user

    @user.profile_picture.purge_later

    flash[:success] = "Switched back to your Gravatar."
    redirect_to edit_user_path(@user.slug)
  end

  def start_sms_auth_verification
    authorize! current_user
    svc = UserService::EnrollSmsAuth.new(current_user)
    svc.start_verification
    # flash[:info] = "Verifying phone number"
    # redirect_to edit_user_path(current_user)
    render json: { message: "started verification successfully" }, status: :ok
  rescue UserService::EnrollSmsAuth::SMSEnrollmentError => e
    render json: { error: e.message }, status: :unprocessable_content
  end

  def complete_sms_auth_verification
    authorize! current_user
    params.require(:code)
    svc = UserService::EnrollSmsAuth.new(current_user)
    svc.complete_verification(params[:code])
    # flash[:success] = "Completed verification"
    # redirect_to edit_user_path(current_user)
    render json: { message: "completed verification successfully" }, status: :ok
  rescue ::Errors::InvalidLoginCode
    # flash[:error] = "Invalid login code"
    # redirect_to edit_user_path(current_user)
    render json: { error: "invalid login code" }, status: :forbidden
  rescue UserService::EnrollSmsAuth::SMSEnrollmentError => e
    render json: { error: e.message }, status: :unprocessable_content
  end

  private

  def set_user
    @user = params[:id] ? User.friendly.find(params[:id]) : current_user
  end

  def set_legal_entity
    @legal_entities = @user.legal_entities
    @legal_entity = @legal_entities.find_by(id: params[:legal_entity_id] || session[:legal_entity_id]) || @user.personal_legal_entity
    session[:legal_entity_id] = @legal_entity.id
  end

  def set_shown_private_feature_previews
    @shown_private_feature_previews = params[:classified_top_secret]&.split(",") || []
  end

  def set_onboarding
    @onboarding = @user.onboarding?
    @hide_seasonal_decorations = true if @onboarding
  end

  def user_params
    attributes = [
      # account
      :full_name,
      :preferred_name,
      :phone_number,
      :birthday,
      :profile_picture,
      :seasonal_themes_enabled,
      # security
      :sessions_reported,
      :session_validity_preference,
      :use_two_factor_authentication,
      # notifications
      :comment_notifications,
      :charge_notifications,
      :monthly_donation_summary,
      :monthly_follower_summary
    ]

    if @user.stripe_cardholder
      attributes << {
        stripe_cardholder_attributes: [
          :stripe_billing_address_line1,
          :stripe_billing_address_line2,
          :stripe_billing_address_city,
          :stripe_billing_address_state,
          :stripe_billing_address_postal_code,
          :stripe_billing_address_country
        ]
      }
    end

    if allowed_to?(:change_pretend_is_not_admin?, @user)
      attributes << :pretend_is_not_admin
    end

    if allowed_to?(:change_admin_settings?, @user)
      attributes << :phone_number_verification_bypassed
    end

    if allowed_to?(:change_access_level?, @user)
      attributes << :access_level
    end

    params.require(:user).permit(attributes)
  end


  def payout_method_details_params
    details_class = LegalEntity::PayoutMethod.details_class_for(params.dig(:user, :payout_method_type))
    return {} unless details_class

    key =
      case details_class.name
      when LegalEntity::PayoutMethod::Wire.name then :payout_method_wire
      when LegalEntity::PayoutMethod::WiseTransfer.name then :payout_method_wise_transfer
      else :payout_method_attributes
      end

    params.require(:user).permit(key => details_class.permitted_attributes)[key] || {}
  end

end
