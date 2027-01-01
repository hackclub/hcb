# frozen_string_literal: true

# == Schema Information
#
# Table name: event_configurations
#
#  id                            :bigint           not null, primary key
#  anonymous_donations           :boolean          default(FALSE)
#  contact_email                 :string
#  cover_donation_fees           :boolean          default(FALSE)
#  donation_redirect_url         :string
#  generate_monthly_announcement :boolean          default(FALSE), not null
#  hide_onboarding_message       :boolean          default(FALSE), not null
#  subevent_name_prefix          :string
#  subevent_plan                 :string
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  event_id                      :bigint           not null
#
# Indexes
#
#  index_event_configurations_on_event_id  (event_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class Event
  class Configuration < ApplicationRecord
    has_paper_trail

    belongs_to :event
    validates_email_format_of :contact_email, allow_nil: true, allow_blank: true
    normalizes :contact_email, with: ->(contact_email) { contact_email.strip.downcase }
    validates :subevent_plan, inclusion: { in: -> { Event::Plan.available_plans.map(&:name) } }, allow_blank: true
    validates :event, uniqueness: true

    # Where donors go after a successful donation, in place of HCB's thank-you
    # page. See Donation::RedirectToken.
    normalizes :donation_redirect_url, with: ->(url) { url.strip.presence }
    validates :donation_redirect_url, length: { maximum: 2000 }
    validate :donation_redirect_url_is_a_secure_link

    after_save :create_or_destroy_monthly_announcement
    after_update -> { ApiEvent.record!(event, :updated) }, if: -> { saved_changes.keys.intersect?(%w[contact_email generate_monthly_announcement subevent_plan]) }
    after_update_commit if: :generate_monthly_announcement_previously_changed? do
      version = self.versions.where_object_changes(generate_monthly_announcement:).last
      whodunnit = version&.whodunnit.present? ? User.find(version.whodunnit) : User.system_user
      if generate_monthly_announcement
        EventMailer.with(event:, whodunnit:).monthly_announcements_enabled.deliver_later
      else
        EventMailer.with(event:, whodunnit:).monthly_announcements_disabled.deliver_later
      end
    end

    private

    # Donation details ride along on the redirect, so it has to be HTTPS. Outside
    # production, plain HTTP to localhost is allowed for trying it out.
    def donation_redirect_url_is_a_secure_link
      return if donation_redirect_url.blank?

      uri = URI.parse(donation_redirect_url)
      local = !Rails.env.production? && uri.host.in?(%w[localhost 127.0.0.1])

      unless uri.host.present? && (uri.scheme == "https" || (uri.scheme == "http" && local))
        errors.add(:donation_redirect_url, "must be a link that starts with https://")
      end
    rescue URI::InvalidURIError
      errors.add(:donation_redirect_url, "must be a link that starts with https://")
    end

    def create_or_destroy_monthly_announcement
      if self.generate_monthly_announcement_previously_changed?
        if self.generate_monthly_announcement
          Announcement::Templates::Monthly.new(event: self.event, author: User.system_user).create if self.event.announcements.all_monthly_for(Date.today).empty?
        else
          monthly_announcement_draft = self.event.announcements.all_monthly_for(Date.today).first
          monthly_announcement_draft&.destroy! unless monthly_announcement_draft&.published?
        end
      end
    end

  end

end
