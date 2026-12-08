# frozen_string_literal: true

class Event
  class HideOnboardingMessagesJob < ApplicationJob
    queue_as :low

    def perform
      hcb_codes_count = HcbCode.where("hcb_codes.event_id = events.id").select("COUNT(*)")
      events = Event.joins(:config)
                    .includes(:config)
                    .where(config: { hide_onboarding_message: false })
                    .select("events.*, (#{hcb_codes_count.to_sql}) AS hcb_codes_count")

      events.find_each do |event|
        next unless event.parent_id.present? || event.hcb_codes_count >= 5

        event.config.update!(hide_onboarding_message: true)
      end
    end

  end

end
