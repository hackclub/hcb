# frozen_string_literal: true

# What a user approved: one consent screen, or one personal access token. It
# owns the tokens issued for it and outlives them, so limits, idempotency keys
# and confirmations survive a token refresh. Only the v5 API uses these; a
# token without one is a v4 token.
# == Schema Information
#
# Table name: api_authorizations
#
#  id                  :bigint           not null, primary key
#  all_organizations   :boolean          default(TRUE), not null
#  created_from_ip     :inet
#  expires_at          :datetime
#  kind                :string           not null
#  last_used_at        :datetime
#  name                :string
#  payment_limit_cents :bigint
#  revoked_at          :datetime
#  scopes              :text             default(""), not null
#  token_last_four     :string
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  application_id      :bigint
#  user_id             :bigint           not null
#
# Indexes
#
#  index_api_authorizations_on_application_id          (application_id)
#  index_api_authorizations_on_expires_at              (expires_at)
#  index_api_authorizations_on_user_id_and_revoked_at  (user_id,revoked_at)
#
# Foreign Keys
#
#  fk_rails_...  (application_id => oauth_applications.id)
#  fk_rails_...  (user_id => users.id)
#
# Check Constraints
#
#  api_authorizations_application_matches_kind  ((application_id IS NULL) = (kind::text = 'personal_access_token'::text))
#  api_authorizations_payment_limit_positive    (payment_limit_cents > 0)
#
class ApiAuthorization < ApplicationRecord
  include PublicActivity::Model
  include Hashid::Rails
  include PublicIdentifiable

  set_public_id_prefix :aut

  MAX_PERSONAL_ACCESS_TOKEN_AGE = 366.days
  MCP_LIFETIME = 90.days
  # Only applications staff trust can ask for these
  RESTRICTED_SCOPES = %w[payment_details:read].freeze

  belongs_to :user
  belongs_to :application, class_name: "Doorkeeper::Application", optional: true
  has_many :api_authorization_organizations, dependent: :delete_all, autosave: true
  has_many :organizations, through: :api_authorization_organizations, source: :event
  has_many :api_tokens, dependent: :restrict_with_exception
  has_many :access_grants, class_name: "Doorkeeper::AccessGrant", dependent: :restrict_with_exception
  has_many :device_grants, class_name: "Doorkeeper::DeviceAuthorizationGrant::DeviceGrant", dependent: :restrict_with_exception

  enum :kind, { oauth: "oauth", personal_access_token: "personal_access_token" }

  scope :not_revoked, -> { where(revoked_at: nil) }
  scope :active, -> { not_revoked.and(where(expires_at: nil).or(where(expires_at: Time.current..))) }

  before_validation :set_mcp_expiry, on: :create

  validates :name, presence: true, length: { maximum: 100 }, if: :personal_access_token?
  validates :expires_at, presence: true, if: :personal_access_token?
  validates :payment_limit_cents, numericality: { only_integer: true, greater_than: 0, less_than: 2**63 }, allow_nil: true

  # What was approved never changes, so it's only checked when it's made
  with_options on: :create do
    validate :scopes_are_registered
    validate :personal_access_token_rules, if: :personal_access_token?
    validate :application_rules, if: :oauth?
    validate :organizations_are_usable
  end

  def scope_list = scopes.to_s.split
  def expired? = expires_at.present? && expires_at.past?
  def revoked? = revoked_at.present?
  def active? = !revoked? && !expired? && !user.locked?
  def mcp? = scope_list.include?(McpController::SCOPE)
  def first_party? = application&.first_party? || false

  def display_name = personal_access_token? ? name : application&.name

  # The organizations the user chose and everything below them, or nil when
  # every organization is allowed.
  def allowed_event_ids
    return if all_organizations?

    @allowed_event_ids ||= Event.self_and_descendant_ids(api_authorization_organizations.select(:event_id)).pluck(:id).to_set
  end

  # Ends the approval and everything that could still be used or exchanged.
  def revoke!(owner: user)
    with_lock do
      next if revoked?

      now = Time.current
      update_columns(revoked_at: now, updated_at: now)
      api_tokens.not_revoked.update_all(revoked_at: now)
      access_grants.where(revoked_at: nil).update_all(revoked_at: now)
      device_grants.delete_all
      create_activity(key: "api_authorization.revoked", owner:, recipient: user, parameters: { "application_name" => display_name })
    end
  end

  def touch_last_used_at
    return if last_used_at&.after?(ApiToken::LAST_USED_AT_COOLDOWN.ago)

    update_columns(last_used_at: Time.current)
  end

  private

  def set_mcp_expiry
    self.expires_at = MCP_LIFETIME.from_now if mcp?
  end

  def scopes_are_registered
    unknown = scope_list - Api::V5::Openapi::Loader.scopes

    errors.add(:scopes, "can't be empty") if scope_list.empty?
    errors.add(:scopes, "include #{unknown.to_sentence}, which HCB doesn't have") if unknown.any?
  end

  def personal_access_token_rules
    # A minute for the time between filling in the form and saving it
    latest = MAX_PERSONAL_ACCESS_TOKEN_AGE.from_now + 1.minute

    errors.add(:expires_at, "must be in the future") if expires_at&.past?
    errors.add(:expires_at, "must be within #{MAX_PERSONAL_ACCESS_TOKEN_AGE.in_days.to_i} days") if expires_at&.after?(latest)
    errors.add(:scopes, "can't include mcp") if mcp?
  end

  def application_rules
    return if application.nil?

    errors.add(:application, "doesn't use v5 of the API") unless application_uses_v5?
    errors.add(:payment_limit_cents, "can't be set for HCB's own apps") if first_party? && payment_limit_cents
    errors.add(:scopes, "include one only trusted applications can have") if scope_list.intersect?(RESTRICTED_SCOPES) && (mcp? || !application.trusted?)

    # AI apps all share one application, which has no scopes of its own but
    # this one. What they get is up to the user.
    return errors.add(:scopes, mcp_application? ? "must include mcp" : "can't include mcp") if mcp? != mcp_application?
    return if mcp_application?

    extra = scope_list - application.scopes.to_a
    errors.add(:scopes, "include #{extra.to_sentence}, which this application can't ask for") if extra.any?
  end

  def application_uses_v5?
    application.api_version == 5 || (mcp_application? && Flipper.enabled?(:mcp_v5_2026, user))
  end

  def mcp_application? = application&.uid == McpService::OauthApplication::UID

  def organizations_are_usable
    chosen = api_authorization_organizations.map(&:event)

    if all_organizations?
      errors.add(:organizations, "can't be listed when every organization is allowed") if chosen.any?
    elsif chosen.empty?
      errors.add(:organizations, "must be chosen")
    elsif !chosen.all? { |event| Authz.for(user).allowed_to?(:show?, event) }
      errors.add(:organizations, "include one you can't see")
    end
  end

end
