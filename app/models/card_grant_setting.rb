# frozen_string_literal: true

# == Schema Information
#
# Table name: card_grant_settings
#
#  id                                :bigint           not null, primary key
#  banned_categories                 :string
#  banned_merchants                  :string
#  block_suspected_fraud             :boolean          default(TRUE), not null
#  category_lock                     :string
#  expiration_preference             :integer          default(365), not null
#  invite_message                    :string
#  keyword_lock                      :string
#  merchant_lock                     :string
#  pre_authorization_required        :boolean          default(FALSE), not null
#  reimbursement_conversions_enabled :boolean          default(TRUE), not null
#  support_message                   :string
#  support_url                       :string
#  created_at                        :datetime         not null
#  updated_at                        :datetime         not null
#  event_id                          :bigint           not null
#
# Indexes
#
#  index_card_grant_settings_on_event_id  (event_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class CardGrantSetting < ApplicationRecord
  SUPPORT_LINK_FORMAT = /\A(https?:\/\/|mailto:)\S/i

  has_paper_trail

  include HasKeywordLock

  belongs_to :event
  validates :event, uniqueness: true
  # Only checked when they change, so that settings saved with an unusable link
  # or a long value before these validations existed can still be updated.
  validate :support_url_is_a_safe_link, if: :support_url_changed?
  MAX_TEXT_LENGTH = 255
  validates :invite_message, length: { maximum: MAX_TEXT_LENGTH }, if: :invite_message_changed?
  validates :support_message, length: { maximum: MAX_TEXT_LENGTH }, if: :support_message_changed?
  validates :support_url, length: { maximum: MAX_TEXT_LENGTH }, if: :support_url_changed?
  serialize :merchant_lock, coder: CommaSeparatedCoder # convert comma-separated merchant list to an array
  serialize :category_lock, coder: CommaSeparatedCoder
  serialize :banned_merchants, coder: CommaSeparatedCoder
  serialize :banned_categories, coder: CommaSeparatedCoder
  alias_attribute :allowed_merchants, :merchant_lock
  alias_attribute :allowed_categories, :category_lock
  alias_attribute :disallowed_merchants, :banned_merchants
  has_many :card_grants, through: :event

  enum :expiration_preference, {
    "90 days": 90,
    "6 months": 183,
    "1 year": 365,
    "2 years": 365 * 2
  }, prefix: :expires_after

  # Whether these settings already limit every grant to approved merchants. If
  # they don't, approving a first merchant would block all the others on grants
  # with no limits of their own, instead of only allowing one more.
  def restricts_merchants?
    merchant_lock.present? || category_lock.present? || keyword_lock.present?
  end

  def support?
    support_message.present? || support_link.present?
  end

  # The support URL, if it's safe to link to. Organizers write it and grantees
  # click on it, so anything other than a web or email link (such as a
  # `javascript:` URL) is nil. Always use this for an `href`, not `support_url`,
  # which may hold values saved before it was validated.
  def support_link
    link = support_url&.strip
    link if link&.match?(SUPPORT_LINK_FORMAT)
  end

  def slack_support?
    return false unless support_url.present?

    URI.parse(support_url)&.host&.end_with?(".slack.com") || false
  rescue URI::Error, ArgumentError
    false
  end

  def email_support?
    support_url&.start_with?("mailto:")
  end

  private

  def support_url_is_a_safe_link
    return if support_url.blank? || support_link.present?

    errors.add(:support_url, "must start with https://, http://, or mailto: (for an email address, use mailto:you@example.com)")
  end

end
