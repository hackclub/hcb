# frozen_string_literal: true

# Where people see the apps and tokens that can use the v5 API as them, make
# tokens of their own, and revoke either.
class ApiAuthorizationsController < ApplicationController
  include ApiAuthorizationConsent

  before_action :refuse_impersonation

  def index
    skip_verify_authorized!
    @authorizations = current_user.api_authorizations.active.includes(:application, :organizations).order(created_at: :desc)
  end

  def new
    authorize! @authorization = ApiAuthorization.new(user: current_user, kind: :personal_access_token), to: :create?
  end

  def create
    @authorization = assign_consent(
      ApiAuthorization.new(user: current_user, kind: :personal_access_token, name: params[:name], scopes: Array(params[:scopes]).join(" "), expires_at:)
    )
    authorize! @authorization, to: :create?
    return render :new, status: :unprocessable_content if @authorization.invalid?
    return unless enforce_sudo_mode

    ApiAuthorization.transaction do
      @authorization.save!
      token = @authorization.api_tokens.create!(user: current_user, scopes: @authorization.scopes, expires_in: (@authorization.expires_at - Time.current).to_i, ip_address: request.remote_ip)
      @token = token.plaintext_token
      @authorization.update_columns(token_last_four: @token.last(4))
      @authorization.create_activity(key: "api_authorization.created", owner: current_user, recipient: current_user, parameters: { "name" => @authorization.name })
    end

    # Shown this once, and never kept by a cache or the browser's history
    response.headers["Cache-Control"] = "no-store"
    render :show_token, status: :created
  end

  def revoke
    authorization = current_user.api_authorizations.find_by_public_id!(params[:id])
    authorize! authorization, to: :revoke?
    authorization.revoke!

    flash[:success] = "#{authorization.display_name} can't use your account anymore."
    redirect_to api_authorizations_path
  end

  private

  def expires_at
    days = params[:expires_in_days].to_s
    days.match?(/\A\d{1,3}\z/) ? days.to_i.days.from_now : nil
  end

  def refuse_impersonation
    return unless current_session&.impersonated?

    skip_verify_authorized!
    redirect_to root_path, flash: { error: "You can't do this while impersonating someone." }
  end

end
