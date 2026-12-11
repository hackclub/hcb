# frozen_string_literal: true

class Event
  class ApplyFeeWaiverJob < ApplicationJob
    queue_as :low

    DATE_LOCK = Date.new(2025, 11, 1)

    def perform
      Event.where(fee_waiver_eligible: true)
           .or(Event.where(fee_waiver_applied: true))
           .includes(:plan)
           .find_each do |event|
        process_event(event)
      end
    end

    private

    def process_event(event)
      if event.fee_waiver_eligible && Date.current < DATE_LOCK
        active_teen_count = event.users.active_teenager.count

        if active_teen_count >= 5
          plan_type =
            if active_teen_count >= 10
              Event::Plan::FeeWaived
            else
              Event::Plan::ThreePointFive
            end

          unless event.plan.instance_of?(plan_type)
            ActiveRecord::Base.transaction do
              event.plan.mark_inactive!(plan_type)
              event.update!(fee_waiver_applied: true)
            end
          end

          return
        end
      end

      return unless event.fee_waiver_applied

      ActiveRecord::Base.transaction do
        event.plan.mark_inactive!(Event::Plan::Standard)
        event.update!(fee_waiver_applied: false)
      end
    end


  end

end
