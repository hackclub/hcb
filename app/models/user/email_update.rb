# frozen_string_literal: true

# == Schema Information
#
# Table name: user_email_updates
#
#  id                             :bigint           not null, primary key
#  aasm_state                     :string           not null
#  authorization_token_bidx       :string
#  authorization_token_ciphertext :text
#  authorized                     :boolean          default(FALSE), not null
#  original                       :string           not null
#  replacement                    :string           not null
#  verification_token_bidx        :string
#  verification_token_ciphertext  :text
#  verified                       :boolean          default(FALSE), not null
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#  updated_by_id                  :bigint
#  user_id                        :bigint           not null
#
# Indexes
#
#  index_user_email_updates_on_authorization_token_bidx  (authorization_token_bidx)
#  index_user_email_updates_on_updated_by_id             (updated_by_id)
#  index_user_email_updates_on_user_id                   (user_id)
#  index_user_email_updates_on_verification_token_bidx   (verification_token_bidx)
#
# Foreign Keys
#
#  fk_rails_...  (updated_by_id => users.id)
#  fk_rails_...  (user_id => users.id)
#
class User
  class EmailUpdate < ApplicationRecord
    include AASM
    has_paper_trail

    # Activities are created by hand (no `tracked`) so only the two states
    # that matter for spotting an account takeover show up in the feed.
    include PublicActivity::Model

    EXPIRATION = 15.minutes

    scope :active, -> { where(aasm_state: :requested, created_at: EXPIRATION.ago..) }

    belongs_to :user
    belongs_to :updated_by, class_name: "User"

    has_encrypted :authorization_token
    blind_index :authorization_token
    has_encrypted :verification_token
    blind_index :verification_token

    before_validation :ensure_tokens

    validate :non_hcb_email
    validate :non_existing_email

    normalizes :original, with: ->(original) { original.strip.downcase }
    normalizes :replacement, with: ->(replacement) { replacement.strip.downcase }

    validates :replacement, nondisposable: true, on: :create

    # Admin changes are confirmed in `before_save` on create, so they skip
    # straight to the `confirmed` activity below.
    after_create :create_requested_activity, unless: :confirmed?

    # Runs after `mark_confirmed`'s `user.update!`, both when a user clicks the
    # last of the two links and when an admin's change is confirmed on create.
    # An `after` hook on the event would fire before an admin's request is
    # inserted, leaving the activity without a trackable.
    after_save :create_confirmed_activity, if: -> { saved_change_to_aasm_state?(to: "confirmed") }

    after_create_commit do
      user.email_updates.requested.excluding(self).each(&:mark_stale!)
      send_emails unless confirmed?
    end

    before_save do
      if updated_by.admin? && updated_by != user
        assign_attributes(authorized: true, verified: true)
      end
      mark_confirmed! if may_mark_confirmed?
    end

    aasm do
      state :requested, initial: true
      state :confirmed
      state :stale

      event :mark_confirmed do
        transitions from: :requested, to: :confirmed do
          guard do
            authorized && verified
          end
        end
        after do
          user.update!(email: replacement)
        end
      end

      event :mark_stale do
        transitions from: :requested, to: :stale
      end
    end

    def self.table_name_prefix
      "user_"
    end

    def send_emails
      User::EmailUpdateMailer.verification(self).deliver_now
      User::EmailUpdateMailer.authorization(self).deliver_now
    end

    private

    def create_requested_activity
      create_activity(key: "user_email_update.requested", owner: updated_by, recipient: user, parameters: activity_parameters)
    end

    def create_confirmed_activity
      create_activity(key: "user_email_update.confirmed", owner: updated_by, recipient: user, parameters: activity_parameters)
    end

    def activity_parameters
      { "original" => original, "replacement" => replacement }
    end

    def ensure_tokens
      self.authorization_token ||= SecureRandom.base58(24)
      self.verification_token  ||= SecureRandom.base58(24)
    end

    def non_hcb_email
      if GSuiteAccount.where(address: replacement).any? || GSuiteAlias.where(address: replacement).any?
        errors.add(:email, "must not be provided through an HCB account's Google Workspace")
      end
    end

    def non_existing_email
      if User.where(email: replacement).any?
        errors.add(:email, "is currently in use on HCB, please use another address")
      end
    end

  end

end
