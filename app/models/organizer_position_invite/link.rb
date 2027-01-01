# frozen_string_literal: true

# == Schema Information
#
# Table name: organizer_position_invite_links
#
#  id             :bigint           not null, primary key
#  deactivated_at :datetime
#  expires_in     :integer          default(2592000), not null
#  legacy_url     :boolean          default(TRUE), not null
#  public_token   :string
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  creator_id     :bigint           not null
#  deactivator_id :bigint
#  event_id       :bigint           not null
#
# Indexes
#
#  idx_on_event_id_created_at_id_46cff3387f                 (event_id,created_at,id)
#  index_organizer_position_invite_links_on_creator_id      (creator_id)
#  index_organizer_position_invite_links_on_deactivator_id  (deactivator_id)
#  index_organizer_position_invite_links_on_event_id        (event_id)
#
# Foreign Keys
#
#  fk_rails_...  (creator_id => users.id)
#  fk_rails_...  (deactivator_id => users.id)
#  fk_rails_...  (event_id => events.id)
#
class OrganizerPositionInvite
  class Link < ApplicationRecord
    include Hashid::Rails
    hashid_config salt: ""

    DEFAULT_EXPIRATION = 30.days
    MAX_EXPIRATION = 3.months
    PUBLIC_ID_PREFIX = "ivl"

    belongs_to :event
    belongs_to :creator, class_name: "User"
    belongs_to :deactivator, class_name: "User", optional: true

    validate :expiration_within_limit, on: :create

    has_many :requests, class_name: "OrganizerPositionInvite::Request", foreign_key: "organizer_position_invite_link_id", inverse_of: :link, dependent: :destroy

    before_validation on: :create do
      self.public_token ||= self.class.generate_public_token
      self.legacy_url = false
    end

    scope :active, -> { where(deactivated_at: nil).where("? <= created_at + expires_in * interval '1 sec'", Time.now) }

    def self.generate_public_token = SecureRandom.alphanumeric(24)

    # Holding a link's ID is what lets someone ask to join, so the ID comes from
    # the random token. `PublicIdentifiable` derives IDs from the numeric key.
    def self.find_by_public_id(id)
      return nil unless id.is_a?(String)

      prefix, token = id.split("_", 2)
      return nil unless prefix == PUBLIC_ID_PREFIX && token.present?

      find_by(public_token: token)
    end

    # Finds a link by the last part of its URL.
    def self.find_by_url_token!(token)
      raise ActiveRecord::RecordNotFound unless token.is_a?(String) && token.present?

      # TODO(2027-01-01): links made before they had tokens were shared with
      # their hashid in the URL. Remove this fallback, and the `legacy_url`
      # column, three months after this runs in production. Those links will have
      # expired by then (see MAX_EXPIRATION).
      find_by(public_token: token) || where(legacy_url: true).find_by_hashid!(token)
    end

    def public_id
      "#{PUBLIC_ID_PREFIX}_#{public_token}"
    end

    # A link without a token hasn't been backfilled yet, so it uses its old URL.
    def to_param
      public_token || super
    end

    def active?
      !deactivated? && !expired?
    end

    def expired?
      Time.now.after?(created_at + expires_in.seconds)
    end

    def deactivated?
      deactivated_at.present?
    end

    def deactivate(user:)
      return false if deactivated?

      update(deactivated_at: Time.now, deactivator: user)
    end

    private

    def expiration_within_limit
      return if expires_in.blank?

      if expires_in.seconds.from_now > MAX_EXPIRATION.from_now
        errors.add(:base, "Expiration date cannot be greater than 3 months from now")
      end
    end

  end

end
