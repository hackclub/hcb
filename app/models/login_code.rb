# frozen_string_literal: true

# == Schema Information
#
# Table name: login_codes
#
#  id          :bigint           not null, primary key
#  code_digest :text
#  ip_address  :inet
#  used_at     :datetime
#  user_agent  :text
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  user_id     :bigint
#
# Indexes
#
#  index_login_codes_on_code     (code)
#  index_login_codes_on_user_id  (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class LoginCode < ApplicationRecord
  self.ignored_columns += ["code"]

  EXPIRATION = 15.minutes

  scope :active, -> { where(used_at: nil, created_at: EXPIRATION.ago..) }

  belongs_to :user

  # The plaintext code. Only the instance that generated it has it: the
  # database stores just `code_digest`.
  attr_accessor :code

  after_initialize :generate_code, if: :new_record?
  before_validation :set_code_digest, if: -> { code.present? }

  validates :code_digest, presence: true

  # Codes are HMACed with a key derived from secret_key_base rather than
  # bcrypted: there are only 10^6 codes, so without a secret anyone who can
  # read `login_codes` could brute-force a digest well within EXPIRATION.
  # Binding the user ID means a digest can't be copied onto another user's code.
  def self.digest(code, user_id:)
    key = Rails.application.key_generator.generate_key("login_code_digest", 32)
    OpenSSL::HMAC.hexdigest("SHA256", key, "#{user_id}:#{code}")
  end

  # @param candidate [String] the code the user entered, without dashes
  # @return [Boolean]
  def matches_code?(candidate)
    return false if code_digest.blank? || candidate.blank?

    ActiveSupport::SecurityUtils.secure_compare(code_digest, self.class.digest(candidate, user_id:))
  end

  # "123456" -> "123-456". Only available on the instance that generated the code.
  def pretty
    code&.scan(/.../)&.join("-")
  end

  def active?
    used_at.nil? && created_at >= EXPIRATION.ago
  end

  private

  def generate_code
    self.code ||= SecureRandom.random_number(1_000_000).to_s.rjust(6, "0")
  end

  def set_code_digest
    self.code_digest = self.class.digest(code, user_id:)
  end

end
