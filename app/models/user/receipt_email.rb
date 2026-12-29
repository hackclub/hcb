# frozen_string_literal: true

# == Schema Information
#
# Table name: user_receipt_emails
#
#  id                            :bigint           not null, primary key
#  email                         :string           not null
#  verification_sent_at          :datetime
#  verification_token_bidx       :string
#  verification_token_ciphertext :text
#  verified_at                   :datetime
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  user_id                       :bigint           not null
#
# Indexes
#
#  index_user_receipt_emails_on_user_id                  (user_id)
#  index_user_receipt_emails_on_user_id_and_email        (user_id,email) UNIQUE
#  index_user_receipt_emails_on_verification_token_bidx  (verification_token_bidx) UNIQUE
#  index_user_receipt_emails_on_verified_email           (email) UNIQUE WHERE (verified_at IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class User
  class ReceiptEmail < ApplicationRecord
    has_paper_trail ignore: [:verification_token_ciphertext, :verification_token_bidx]

    EXPIRATION = 24.hours
    RESEND_COOLDOWN = 1.minute
    MAX_PER_USER = 10

    belongs_to :user

    has_encrypted :verification_token
    blind_index :verification_token

    normalizes :email, with: ->(email) { email.strip.downcase }

    scope :verified, -> { where.not(verified_at: nil) }
    scope :pending, -> { where(verified_at: nil) }
    scope :verifiable, -> { pending.where(verification_sent_at: EXPIRATION.ago..) }
    scope :ordered, -> { order(Arel.sql("verified_at IS NULL ASC"), created_at: :asc) }

    before_validation :prepare_verification, on: :create, unless: :verified?

    validates :email, presence: true
    validates_email_format_of :email, if: -> { email.present? }
    validates :email, nondisposable: { message: User::EMAIL_TYPO_MESSAGE }, on: :create, if: -> { email.present? }
    validates :email, uniqueness: { scope: :user_id, message: "has already been added" }
    validate :not_users_primary_email
    validate :not_receipt_bin_address
    validate :within_user_limit, on: :create
    # Only enforced once inbox ownership is proven so adding an unverified
    # address cannot probe whether another HCB account uses it.
    validate :not_claimed_by_another_user, if: :verified?

    after_create_commit :send_verification_email, unless: :verified?
    after_update_commit :notify_primary_email_verified, if: -> { saved_change_to_verified_at?(from: nil) }

    def self.table_name_prefix
      "user_"
    end

    def verified?
      verified_at.present?
    end

    def pending?
      !verified?
    end

    def verification_expired?
      pending? && (verification_sent_at.nil? || verification_sent_at < EXPIRATION.ago)
    end

    def can_resend?
      pending? && (verification_sent_at.nil? || verification_sent_at <= RESEND_COOLDOWN.ago)
    end

    def send_verification_email
      User::ReceiptEmailMailer.with(receipt_email_id: id).verification.deliver_later
    end

    def resend_verification!
      return false if verified?

      unless can_resend?
        errors.add(:base, "Please wait a minute before resending the verification email.")
        return false
      end

      return false unless update(
        verification_token: SecureRandom.base58(24),
        verification_sent_at: Time.current
      )

      send_verification_email
      true
    end

    def verify!
      return false if verified?

      transaction do
        update!(verified_at: Time.current, verification_token: nil)
      end
      true
    rescue ActiveRecord::RecordNotUnique
      self.verified_at = nil
      errors.add(:email, "is already linked to another HCB account")
      raise ActiveRecord::RecordInvalid, self
    end

    private

    def notify_primary_email_verified
      User::SecurityMailer.security_configuration_changed(
        user:,
        change: "Receipt email #{email} was added"
      ).deliver_later
    end

    def prepare_verification
      self.verification_token ||= SecureRandom.base58(24)
      self.verification_sent_at ||= Time.current
    end

    def not_users_primary_email
      return if email.blank? || user.nil?

      if user.email == email
        errors.add(:email, "is already your primary HCB email")
      end
    end

    def not_receipt_bin_address
      return if email.blank?

      if ReceiptBinMailbox::RECEIPTS_ADDRESSES.include?(email) || email.end_with?("@#{MailboxAddress::EMAIL_DOMAIN}")
        errors.add(:email, "can't be an HCB Receipt Bin address")
      end
    end

    def within_user_limit
      return if user.nil?

      if user.receipt_emails.count >= MAX_PER_USER
        errors.add(:base, "You can add at most #{MAX_PER_USER} additional receipt emails.")
      end
    end

    def not_claimed_by_another_user
      return if email.blank?

      claimed_by_primary = User.where(verified: true).where.not(id: user_id).exists?(email:)
      claimed_by_secondary = self.class.verified.where.not(id:).exists?(email:)

      if claimed_by_primary || claimed_by_secondary
        errors.add(:email, "is already linked to another HCB account")
      end
    end

  end

end
