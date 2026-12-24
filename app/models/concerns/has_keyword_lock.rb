# frozen_string_literal: true

# `keyword_lock` is a regular expression, written by organizers, which merchant
# names are matched against when authorizing a card grant's charges.
module HasKeywordLock
  extend ActiveSupport::Concern

  MAXIMUM_KEYWORD_LOCK_LENGTH = 1_000

  # Why this can't be used as a `keyword_lock`, or nil if it can.
  def self.error_for(keyword_lock)
    return if keyword_lock.blank?
    return "is too long (maximum is #{MAXIMUM_KEYWORD_LOCK_LENGTH} characters)" if keyword_lock.length > MAXIMUM_KEYWORD_LOCK_LENGTH

    Regexp.new(keyword_lock)
    nil
  rescue RegexpError => e
    # Ruby ends the message with the whole pattern
    "must be a valid regular expression (#{e.message.delete_suffix(": /#{keyword_lock}/")})"
  end

  included do
    # Only checked when it changes, so that records saved with an unusable
    # pattern before this validation existed can still be updated.
    validate :keyword_lock_is_usable, if: :keyword_lock_changed?
  end

  private

  def keyword_lock_is_usable
    # Not `keyword_lock`, which falls back to the organization's on CardGrant
    error = HasKeywordLock.error_for(self[:keyword_lock])
    errors.add(:keyword_lock, error) if error
  end

end
