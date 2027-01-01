# frozen_string_literal: true

# == Schema Information
#
# Table name: api_tokens
#
#  id                       :bigint           not null, primary key
#  expires_in               :integer
#  ip_address               :inet
#  last_used_at             :datetime
#  refresh_token_bidx       :text
#  refresh_token_ciphertext :text
#  revoked_at               :datetime
#  scopes                   :string
#  token_bidx               :string
#  token_ciphertext         :text
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  access_grant_id          :bigint
#  api_authorization_id     :bigint
#  application_id           :bigint
#  user_id                  :bigint           not null
#
# Indexes
#
#  index_api_tokens_on_access_grant_id       (access_grant_id)
#  index_api_tokens_on_api_authorization_id  (api_authorization_id)
#  index_api_tokens_on_application_id        (application_id)
#  index_api_tokens_on_ip_address            (ip_address)
#  index_api_tokens_on_last_used_at          (last_used_at)
#  index_api_tokens_on_refresh_token_bidx    (refresh_token_bidx) UNIQUE
#  index_api_tokens_on_token_bidx            (token_bidx) UNIQUE
#  index_api_tokens_on_user_id               (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (access_grant_id => oauth_access_grants.id) ON DELETE => nullify
#  fk_rails_...  (api_authorization_id => api_authorizations.id)
#  fk_rails_...  (user_id => users.id)
#
class ApiToken < ApplicationRecord
  include ::Doorkeeper::Orm::ActiveRecord::Mixins::AccessToken
  # No `tracked`: apps refresh their tokens every two hours, and each refresh
  # creates and revokes a row. Activities are only created for things the
  # user did (see the `create_*_activity` methods below).
  include PublicActivity::Model

  self.table_name = "api_tokens"

  alias_attribute :resource_owner_id, :user_id

  PREFIX = "hcb_"
  SIZE = 32

  scope :not_expired, -> { where(expires_in: nil).or(where("(api_tokens.created_at + make_interval(secs => expires_in)) >= ?", Time.now)) }
  scope :not_revoked, -> { where(revoked_at: nil).or(where(revoked_at: Time.now..)) }

  scope :accessible, -> { not_expired.and(not_revoked) }
  scope :from_trusted_application, -> { joins(:application).where(oauth_applications: { trusted: true }) }

  LAST_USED_AT_COOLDOWN = 5.minutes

  has_encrypted :token
  has_encrypted :refresh_token
  blind_index :token
  blind_index :refresh_token

  belongs_to :user
  # The approval this token came from (see the Doorkeeper initializer). Tokens
  # from before we recorded it, and from the device flow, have none.
  belongs_to :access_grant, class_name: "Doorkeeper::AccessGrant", optional: true

  # What the user approved, for tokens of the v5 API. The v4 API and the current
  # MCP server refuse a token that has one, and v5 refuses a token that doesn't.
  belongs_to :api_authorization, optional: true

  def self.generate(options = {})
    token_size = options.delete(:size) || SIZE
    PREFIX + SecureRandom.urlsafe_base64(token_size)
  end

  def touch_last_used_at
    return if last_used_at&.after?(LAST_USED_AT_COOLDOWN.ago) # prevent spamming writes

    update_columns(last_used_at: Time.now)
  end

  # Tokens for the MCP server (/mcp). They only work there, not on the v4 API.
  def mcp? = scopes.include?(McpController::SCOPE)

  def geocode_result
    return nil unless ip_address.present?
    return @geocode_result if defined?(@geocode_result)

    @geocode_result = Geocoder.search(ip_address.to_s)&.first
  end

  def latitude
    geocode_result&.latitude
  end

  def longitude
    geocode_result&.longitude
  end

  # The app's name is stored on the activity because apps can be deleted.
  # Never put the token itself (or its refresh token) in the parameters.

  def create_authorized_activity
    create_activity(key: "api_token.authorized", owner: user, recipient: user, parameters: { "application_name" => application&.name, "scopes" => scopes.to_a })
  end

  def create_revoked_activity(owner:)
    create_activity(key: "api_token.revoked", owner:, recipient: user, parameters: { "application_name" => application&.name })
  end

  def create_signed_out_activity
    create_activity(key: "api_token.signed_out", owner: user, recipient: user, parameters: { "application_name" => application&.name })
  end

  def create_made_eternal_activity(owner:)
    create_activity(key: "api_token.made_eternal", owner:, recipient: user, parameters: { "application_name" => application&.name })
  end

end
