# frozen_string_literal: true

# == Schema Information
#
# Table name: event_plans
#
#  id          :bigint           not null, primary key
#  aasm_state  :string           not null
#  inactive_at :datetime
#  type        :string
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  event_id    :bigint           not null
#
# Indexes
#
#  index_event_plans_on_event_id    (event_id)
#  index_event_plans_on_updated_at  (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class Event
  class Plan
    class SalaryAccount < FeeWaived
      def label
        "salary account"
      end

      def description
        "Used for living expense reimbursement. Has access to all standard features (except perks)."
      end

      def features
        super + %w[unrestricted_disbursements]
      end

      def omit_stats
        true
      end

      def card_lockable?
        false
      end

      def liability?
        true
      end

    end

  end

end
