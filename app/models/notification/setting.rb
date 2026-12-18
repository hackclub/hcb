# frozen_string_literal: true

# == Schema Information
#
# Table name: notification_settings
#
#  id         :bigint           not null, primary key
#  config     :jsonb            not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  event_id   :bigint
#  user_id    :bigint           not null
#
# Indexes
#
#  index_notification_settings_on_event_id        (event_id)
#  index_notification_settings_on_user_and_event  (user_id,event_id) UNIQUE WHERE (event_id IS NOT NULL)
#  index_notification_settings_on_user_defaults   (user_id) UNIQUE WHERE (event_id IS NULL)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (user_id => users.id)
#
# Check Constraints
#
#  notification_settings_config_is_object  (jsonb_typeof(config) = 'object'::text)
#
module Notification
  # What someone changed about their notifications: for every organization
  # (no event), or for one organization they're on the team of.
  #
  # `config` maps Notification::Type keys to a frequency, and only holds the
  # types they changed. Everything else falls through: an organization's
  # setting to their defaults, and their defaults to the type's own default.
  # Read settings through Notification::Preferences, which does that.
  class Setting < ApplicationRecord
    has_paper_trail

    belongs_to :user
    belongs_to :event, optional: true

    # One row per user and organization, which the table's unique indexes
    # enforce. There's deliberately no uniqueness validation: it would turn the
    # race `choose!` recovers from into a validation error.
    validate :config_holds_known_frequencies
    validate :user_is_on_the_team, if: -> { event.present? && (new_record? || event_id_changed?) }

    scope :defaults, -> { where(event_id: nil) }
    scope :for_organizations, -> { where.not(event_id: nil) }

    # Saves what someone picked on the settings page: `frequencies` maps type
    # keys to the frequency shown for each. See #choose for what gets stored.
    def self.choose!(user:, frequencies:, event: nil)
      transaction do
        # Locked, so two saves at once can't each write back a config that is
        # missing the other's change. When both are the first save, the one
        # that loses the insert picks up the winner's row, locked
        # (find_or_create_by! falls back to create_or_find_by!).
        setting = lock.find_or_create_by!(user:, event:)
        setting.choose(frequencies)
        setting.save!
        setting
      end
    end

    # Forgets what someone chose for one type, so it follows its fallback again
    def self.reset!(user:, type:, event: nil)
      transaction do
        setting = lock.find_by(user:, event:)
        setting&.update!(config: setting.config.except(Type[type].key))
        setting
      end
    end

    # The frequency stored for `type`, if they changed it here. Anything
    # that isn't a frequency (a hand-edited row, a value from a newer release)
    # counts as not set, so the notification falls back to being sent as usual.
    def chosen_frequency(type)
      config[Type[type].key].presence_in(FREQUENCIES)
    end

    def customized?(type = nil)
      type ? chosen_frequency(type).present? : customized_count.positive?
    end

    def customized_count = Notification.types.count { |type| chosen_frequency(type) }

    # Stores only what they changed:
    # - a frequency equal to what's already in effect is left alone, so a
    #   setting they never touched keeps following its fallback, and one they
    #   pinned stays pinned even if the fallback has since caught up with it;
    # - changing a setting back to its fallback un-pins it;
    # - anything else is pinned.
    # Types that aren't in `frequencies` aren't touched.
    def choose(frequencies)
      preferences = Preferences.new([user])
      # Stored values that aren't a frequency already count as not set (see #chosen_frequency)
      self.config = config.reject { |key, frequency| Type.exists?(key) && FREQUENCIES.exclude?(frequency) }

      frequencies.each do |key, frequency|
        next unless Type.exists?(key)

        type = Type[key]
        frequency = frequency.to_s
        fallback = preferences.fallback_frequency(user, type, event:)
        next if frequency == (chosen_frequency(type) || fallback)

        if frequency == fallback
          self.config = config.except(type.key)
        else
          self.config = config.merge(type.key => frequency)
        end
      end
    end

    private

    # Keys that aren't a current type are left alone rather than rejected or
    # removed: during a deploy, or after a rollback, they may belong to a type
    # only another release knows about.
    def config_holds_known_frequencies
      return errors.add(:config, "must be a hash") unless config.is_a?(Hash)

      config.each do |key, frequency|
        next unless Type.exists?(key)

        errors.add(:config, "has an unknown frequency for #{key}") unless FREQUENCIES.include?(frequency)
      end
    end

    def user_is_on_the_team
      return if user.nil? || user.organizer_positions.exists?(event:)

      errors.add(:event, "must be an organization they're on the team of")
    end

  end
end
