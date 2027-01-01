# frozen_string_literal: true

# A request a client may send again. Its response is kept so that the retry
# gets the same one and nothing runs twice.
class ApiIdempotencyKey < ApplicationRecord
  ABANDONED_AFTER = 60.seconds
  RETENTION = { optional: 24.hours, required: 30.days }.freeze

  belongs_to :api_authorization

  has_encrypted :response_body

  enum :state, { in_progress: "in_progress", completed: "completed" }

  scope :expired, -> { where(expires_at: ..Time.current) }

  def running? = in_progress? && locked_at.after?(ABANDONED_AFTER.ago)

  # "abc" and abc are the same key
  def self.normalize(value)
    value = value.to_s
    value = value[1..-2] if value.length >= 2 && value.start_with?('"') && value.end_with?('"')
    value
  end

end
