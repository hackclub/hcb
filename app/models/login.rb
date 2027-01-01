# frozen_string_literal: true

# == Schema Information
#
# Table name: logins
#
#  id                       :bigint           not null, primary key
#  aasm_state               :string           not null
#  authentication_factors   :jsonb
#  browser_token_ciphertext :text
#  completed_at             :datetime
#  is_reauthentication      :boolean          default(FALSE), not null
#  state                    :jsonb
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  referral_link_id         :bigint
#  user_id                  :bigint           not null
#  user_session_id          :bigint
#
# Indexes
#
#  index_logins_on_referral_link_id        (referral_link_id)
#  index_logins_on_user_id_and_created_at  (user_id,created_at)
#  index_logins_on_user_session_id         (user_session_id)
#
class Login < ApplicationRecord
  include AASM

  include Hashid::Rails
  hashid_config salt: ""

  belongs_to :user
  belongs_to :user_session, class_name: "User::Session", optional: true
  has_many :attempts, class_name: "Login::Attempt", inverse_of: :login

  scope(:initial, -> { where(is_reauthentication: false) })
  scope(:reauthentication, -> { where(is_reauthentication: true) })

  belongs_to :referral_link, class_name: "Referral::Link", optional: true

  has_encrypted :browser_token
  before_validation :ensure_browser_token

  AUTHENTICATION_FACTORS = %i[webauthn email sms totp backup_code].freeze
  store_accessor :authentication_factors, *AUTHENTICATION_FACTORS, prefix: :authenticated_with

  store_accessor :state, :return_to, :purpose

  # The passkey or security key used on this login, if it said it verified its
  # user (fingerprint, face or PIN). Kept out of `authentication_factors`, whose
  # keys are all sign-in methods.
  store_accessor :state, :user_verified_credential_id

  EXPIRATION = 15.minutes

  scope :active, -> { where(created_at: EXPIRATION.ago..) }

  has_paper_trail skip: [:browser_token]

  validate do
    if user_session.present? && !complete?
      # how did we create session when it's not complete?!
      Rails.error.unexpected "An incomplete login #{id} has a session #{user_session.id} present."
      errors.add(:base, "An incomplete login has a session present.")
    end
  end

  validate do
    if state.to_json.bytesize > 10.kilobytes
      errors.add(:base, "Login state exceeds 10KB.")
    end
  end

  validate do
    if user_session.present? && user_session.user_id != user_id
      Rails.error.unexpected "A login with a session present has a user_session.user_id (#{user_session.user_id}) / user_id (#{user_id}) mismatch."
      errors.add(:base, "A login with a session present has a user_session.user / user mismatch.")
    end
  end

  validate do
    if user_session.present? && user_session.unverified?
      # Unverified sessions by definition do not have auth (aka, no Login)
      errors.add(:user_session, "must be verified")
    end
  end

  aasm do
    state :incomplete, initial: true
    state :complete

    event :mark_complete do
      transitions from: :incomplete, to: :complete do
        guard do
          authentication_factors_count >= required_authentication_factors_count
        end
        after do
          self.completed_at ||= Time.current
        end
      end

      after do
        trust_user_verified_credential
      end
    end
  end

  before_save do
    mark_complete! if may_mark_complete?
  end

  before_create(:sync_is_reauthentication)

  def for_application?
    purpose == "application"
  end

  def for_first?
    purpose == "first"
  end

  def authentication_factors_count
    # Having the key is one factor. Being verified by it is another, but only for
    # someone who chose that.
    passkey_is_both_factors = user&.use_passkey_as_both_factors? && user_verified_credential&.trusted_as_both_factors?

    methods_used_count + (passkey_is_both_factors ? 1 : 0)
  end

  def ensure_browser_token
    # Avoid generating a new token if one is already encrypted
    return if self[:browser_token_ciphertext].present?

    self.browser_token ||= SecureRandom.base58(24)
  end

  def email_available?
    !authenticated_with_email
  end

  def sms_available?
    !authenticated_with_sms && user.phone_number_verified
  end

  def webauthn_available?
    !authenticated_with_webauthn && user.webauthn_credentials.any?
  end

  def totp_available?
    !authenticated_with_totp && user.totp.present?
  end

  def backup_code_available?
    !authenticated_with_backup_code && user.backup_codes_enabled?
  end

  def available_factors
    factors = []
    factors << :sms if sms_available?
    factors << :email if email_available?
    factors << :webauthn if webauthn_available?
    factors << :totp if totp_available?
    factors << :backup_code if backup_code_available?
    factors
  end

  def reauthentication?
    is_reauthentication?
  end

  private

  def methods_used_count
    authentication_factors&.values&.count(true) || 0
  end

  def user_verified_credential
    return if user_verified_credential_id.nil?

    user.webauthn_credentials.find_by(id: user_verified_credential_id)
  end

  # Using a key alongside an emailed code shows that the person it verifies is
  # the account's owner, so from the next login it can be enough by itself. Only
  # the emailed code counts: it's the one method a signed-in session can't set
  # up for itself (changing the email takes the old inbox).
  # Recorded even if the user hasn't turned that on, so it works once they do.
  def trust_user_verified_credential
    return unless authenticated_with_webauthn && authenticated_with_email

    credential = user_verified_credential
    return if credential.nil? || credential.trusted_as_both_factors?

    credential.update!(trusted_as_both_factors_at: Time.current)
  end

  # The number of authentication factors required to consider this login
  # complete (based on the user's 2FA setting and whether this is a
  # reauthentication)
  #
  # @return [Integer]
  def required_authentication_factors_count
    if user.use_two_factor_authentication? && !reauthentication?
      2
    else
      1
    end
  end

  def sync_is_reauthentication
    self.is_reauthentication = reauthentication?
  end

end
