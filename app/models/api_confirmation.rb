# frozen_string_literal: true

# An AI app asking its user whether it may do something that matters. The user
# answers on the website; the request only runs when the app sends it again.
class ApiConfirmation < ApplicationRecord
  include Hashid::Rails
  include PublicIdentifiable

  set_public_id_prefix :cnf

  LIFETIME = 30.minutes
  RETENTION = 30.days
  MAX_PENDING = 10
  MAX_PER_HOUR = 30

  belongs_to :user
  belongs_to :api_authorization
  belongs_to :event, optional: true
  belongs_to :approved_session, class_name: "User::Session", optional: true

  has_encrypted :request

  enum :status, {
    pending: "pending", approved: "approved", denied: "denied",
    executing: "executing", consumed: "consumed", expired: "expired"
  }

  before_validation(on: :create) { self.expires_at ||= LIFETIME.from_now }

  validates :summary, presence: true, length: { maximum: 200 }

  scope :unexpired, -> { where(expires_at: Time.current..) }
  scope :overdue, -> { where(status: %w[pending approved executing], expires_at: ..Time.current) }

  def past_expiry? = expires_at.past?
  def answerable? = pending? && !past_expiry?

  # False when someone else answered first.
  def answer!(status, session:)
    attributes = { status:, updated_at: Time.current }
    attributes.merge!(status == :approved ? { approved_at: Time.current, approved_session_id: session&.id } : { denied_at: Time.current })

    self.class.where(id:, status: :pending).unexpired.update_all(attributes) == 1
  end

  # Only one request gets to run with an approval.
  def claim! = self.class.where(id:, status: :approved).unexpired.update_all(status: :executing, updated_at: Time.current) == 1

  def finish!(succeeded)
    attributes = succeeded ? { status: :consumed, consumed_at: Time.current } : { status: :approved }
    self.class.where(id:, status: :executing).update_all(**attributes, updated_at: Time.current)
  end

  def request_data = JSON.parse(request, symbolize_names: true)

end
