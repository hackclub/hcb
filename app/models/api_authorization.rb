# frozen_string_literal: true

# What a user approved: one consent screen, or one personal access token. It
# owns the tokens issued for it and outlives them, so limits, idempotency keys
# and confirmations survive a token refresh. Only the v5 API uses these; a
# token without one is a v4 token.
class ApiAuthorization < ApplicationRecord
  include PublicActivity::Model
  include Hashid::Rails
  include PublicIdentifiable

  set_public_id_prefix :aut

  MAX_PERSONAL_ACCESS_TOKEN_AGE = 366.days
  MCP_LIFETIME = 90.days
  LAST_USED_AT_COOLDOWN = ApiToken::LAST_USED_AT_COOLDOWN
  RESTRICTED_SCOPES = %w[payment_details:read].freeze

  belongs_to :user
  belongs_to :application, class_name: "Doorkeeper::Application", optional: true
  has_many :api_authorization_organizations, dependent: :delete_all, autosave: true
  has_many :organizations, through: :api_authorization_organizations, source: :event
  has_many :api_tokens, dependent: :restrict_with_exception
  has_many :access_grants, class_name: "Doorkeeper::AccessGrant", dependent: :restrict_with_exception
  has_many :device_grants, class_name: "Doorkeeper::DeviceAuthorizationGrant::DeviceGrant", dependent: :restrict_with_exception

  enum :kind, { oauth: "oauth", personal_access_token: "personal_access_token" }

  scope :active, -> { where(revoked_at: nil).and(where(expires_at: nil).or(where(expires_at: Time.current..))) }

  before_validation :set_mcp_expiry, on: :create

  validates :name, presence: true, length: { maximum: 100 }, if: :personal_access_token?
  validates :expires_at, presence: true, if: :personal_access_token?
  validates :payment_limit_cents, numericality: { only_integer: true, greater_than: 0, less_than: 2**63 }, allow_nil: true

  with_options on: :create do
    validate :scopes_are_registered
    validate :personal_access_token_rules, if: :personal_access_token?
    validate :oauth_rules, if: :oauth?
    validate :mcp_rules, if: :mcp?
    validate :organizations_are_usable
    validate :first_party_has_no_limit
  end

  def scope_list = scopes.to_s.split
  def expired? = expires_at.present? && expires_at.past?
  def revoked? = revoked_at.present? && !revoked_at.future?
  def active? = !revoked? && !expired? && !user.locked?
  def mcp? = scope_list.include?(McpController::SCOPE)
  def first_party? = application&.first_party? || false

  def display_name = personal_access_token? ? name : application&.name

  # nil when every organization is allowed. Kept for the request: the policies
  # ask for it about every record.
  def allowed_event_ids
    return if all_organizations?

    cache = (Current.role_at_least_cache ||= {})
    cache[[:api_authorization, id]] ||= Event.self_and_descendant_ids(api_authorization_organizations.select(:event_id)).pluck(:id).to_set
  end

  def revoke!(owner: user)
    transaction do
      lock!
      return if revoked?

      now = Time.current
      update_columns(revoked_at: now, updated_at: now)
      api_tokens.where(revoked_at: nil).update_all(revoked_at: now, updated_at: now)
      access_grants.where(revoked_at: nil).update_all(revoked_at: now)
      device_grants.delete_all
      create_activity(key: "api_authorization.revoked", owner:, recipient: user, parameters: { "application_name" => display_name })
    end
  end

  def touch_last_used_at
    return if last_used_at&.after?(LAST_USED_AT_COOLDOWN.ago)

    update_columns(last_used_at: Time.current)
  end

  private

  def set_mcp_expiry
    self.expires_at = MCP_LIFETIME.from_now if mcp?
  end

  def scopes_are_registered
    errors.add(:scopes, "must not be empty") if scope_list.empty?

    unknown = scope_list - Api::V5::Openapi::Loader.scopes
    errors.add(:scopes, "include #{unknown.to_sentence}, which HCB doesn't have") if unknown.any?
    errors.add(:scopes, "can't include staff access") if admin_scopes? && !Api::V5.admin_phase?
  end

  def admin_scopes? = scope_list.any? { |scope| scope.start_with?("admin:") }

  def personal_access_token_rules
    errors.add(:expires_at, "must be in the future") if expires_at&.past?
    errors.add(:expires_at, "must be within #{MAX_PERSONAL_ACCESS_TOKEN_AGE.in_days.to_i} days") if expires_at&.after?(MAX_PERSONAL_ACCESS_TOKEN_AGE.from_now + 1.minute)
    errors.add(:scopes, "can't include mcp") if mcp?
  end

  def oauth_rules
    return if application.nil?

    allowed = mcp_application? ? Api::V5::Mcp.scopes : application.scopes.to_a
    extra = scope_list - allowed
    errors.add(:scopes, "include #{extra.to_sentence}, which this application can't ask for") if extra.any?
    errors.add(:scopes, "include one only trusted applications can have") if scope_list.intersect?(RESTRICTED_SCOPES) && !application.trusted?

    unless application.api_version == 5 || (mcp_application? && Flipper.enabled?(:mcp_v5_2026, user))
      errors.add(:application, "doesn't use v5 of the API")
    end
    errors.add(:scopes, "must include mcp") if mcp_application? && !mcp?
    errors.add(:scopes, "can't include mcp") if !mcp_application? && mcp?
  end

  def mcp_rules
    errors.add(:scopes, "can't include bank details over MCP") if scope_list.intersect?(RESTRICTED_SCOPES)
    errors.add(:scopes, "can't include staff access over MCP") if admin_scopes?
  end

  def organizations_are_usable
    chosen = api_authorization_organizations.map(&:event)
    return errors.add(:organizations, "can't be listed when every organization is allowed") if all_organizations? && chosen.any?
    return if all_organizations?

    errors.add(:organizations, "must be chosen") if chosen.empty?
    errors.add(:organizations, "can't be limited with staff access") if admin_scopes?
    errors.add(:organizations, "include one you can't see") unless chosen.all? { |event| event && Authz.for(user).allowed_to?(:show?, event) }
  end

  def first_party_has_no_limit
    errors.add(:payment_limit_cents, "can't be set for HCB's own apps") if first_party? && payment_limit_cents
  end

  def mcp_application? = application&.uid == McpService::OauthApplication::UID

end
