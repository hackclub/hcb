# frozen_string_literal: true

# A file waiting to be used by another request. Attached to nothing, seen only
# by the authorization that made it, and used once.
class ApiUpload < ApplicationRecord
  include Hashid::Rails
  include PublicIdentifiable

  set_public_id_prefix :upl

  LIFETIME = 1.hour
  URL_LIFETIME = 15.minutes

  belongs_to :api_authorization
  belongs_to :user

  has_one_attached :file

  # Where to send the file. Only known to the request that makes the upload
  attr_accessor :upload_url, :upload_headers

  enum :status, { waiting_for_file: "waiting_for_file", ready: "ready", consumed: "consumed", expired: "expired" }

  validates :filename, presence: true, length: { maximum: 255 }
  validates :content_type, presence: true, length: { maximum: 255 }
  validates :byte_size, numericality: { greater_than: 0, less_than_or_equal_to: Receipt::MAX_FILE_SIZE }
  validates :sha256, format: { with: /\A\h{64}\z/ }, allow_nil: true

  before_validation(on: :create) { self.expires_at ||= LIFETIME.from_now }

  scope :stale, -> { where(status: %w[waiting_for_file ready expired], expires_at: ..Time.current) }

  def past_expiry? = expires_at.past?
  def usable? = ready? && !past_expiry?

  def api_status
    return "expired" if past_expiry? && !consumed?

    status
  end

  # Marks the upload ready once the whole file it was promised has arrived.
  # The storage URL can be used more than once until it expires, so this runs
  # at most once and keeps its own record of the checksum.
  def check_for_file!
    return unless waiting_for_file? && !past_expiry? && file.attached?

    with_lock do
      next unless waiting_for_file? && file.blob.service.exist?(file.blob.key)

      digest = Digest::SHA256.new
      size = 0
      file.blob.service.download(file.blob.key) do |chunk|
        size += chunk.bytesize
        digest << chunk
        break if size > byte_size
      end
      next if size != byte_size || (sha256 && !ActiveSupport::SecurityUtils.secure_compare(digest.hexdigest, sha256.downcase))

      update!(status: :ready, sha256: digest.hexdigest)
    end
  end

end
