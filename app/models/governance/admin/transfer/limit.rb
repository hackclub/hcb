# frozen_string_literal: true

# == Schema Information
#
# Table name: governance_admin_transfer_limits
#
#  id           :bigint           not null, primary key
#  amount_cents :integer          not null
#  boost_reason :text
#  boosts       :text
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  user_id      :bigint           not null
#
# Indexes
#
#  index_governance_admin_transfer_limits_on_user_id  (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
module Governance
  module Admin
    module Transfer
      class Limit < ApplicationRecord
        WINDOW_DURATION = 1.day

        class MissingApprovalLimitError < Governance::Error; end

        has_paper_trail

        belongs_to :user

        has_many :approval_attempts,
                 class_name: "Governance::Admin::Transfer::ApprovalAttempt",
                 foreign_key: "governance_admin_transfer_limit_id",
                 inverse_of: :limit

        # Every boost this limit has had, oldest first (see Boost). Granting,
        # using and revoking a boost are each an update to the limit, so its
        # PaperTrail history says who did each and when. `boost_reason` is the
        # reason given for the latest grant, so each grant's version has its own.
        serialize :boosts, coder: Boost::ListCoder

        monetize :amount_cents
        validates :amount_cents, presence: true, numericality: { greater_than_or_equal_to: 0 }

        validates :user, uniqueness: true
        validate :user_is_admin, on: :create

        # A transfer may have several approved attempts by the same user if its
        # amount was increased after approval. Each records the full amount
        # approved at that time, so only count the largest one per transfer.
        # Only attempts inside the window count. If a transfer was first
        # approved before the window and increased inside it, the full
        # increased amount counts here, even though `Decision` only checked
        # the increase against the limit.
        #
        # Includes the parts of approvals that boosts covered. The usual limit
        # had to be used up before a boost was, so this only matters if the
        # usual limit is raised again within the window.
        monetize def used_amount_cents
          approval_attempts.approved
                           .where(created_at: self.class.current_window)
                           .group(:transfer_type, :transfer_id)
                           .maximum(:attempted_amount_cents)
                           .values
                           .sum
        end

        # Never negative, even if the usual limit was lowered after it was used.
        monetize def usual_remaining_amount_cents = [amount_cents - used_amount_cents, 0].max

        # Soonest to expire first, the order approvals use them in
        def active_boosts = boosts.select(&:active?).sort_by(&:expires_at)

        monetize def boost_amount_cents = active_boosts.sum(&:amount_cents)

        monetize def effective_amount_cents = amount_cents + boost_amount_cents

        monetize def remaining_amount_cents = usual_remaining_amount_cents + boost_amount_cents

        # Returns the new boost, or nil with the problems in `errors`.
        def grant_boost(amount_cents:, duration_in_hours:, reason:)
          duration_in_hours = Integer(duration_in_hours, exception: false)

          errors.clear
          errors.add(:base, "Boost amount must be greater than $0") unless amount_cents.to_i.positive?
          errors.add(:base, "Boost duration must be between #{Boost::MINIMUM_DURATION_IN_HOURS} and #{Boost::MAXIMUM_DURATION_IN_HOURS} hours") unless duration_in_hours.in?(Boost::DURATION_IN_HOURS)
          errors.add(:base, "Boost reason can't be blank") if reason.blank?
          return if errors.any?

          boost = Boost.new(amount_cents:, expires_at: duration_in_hours.hours.from_now)

          with_lock do
            self.boosts += [boost]
            # Recorded in this grant's version even if it repeats the last one
            boost_reason_will_change!
            self.boost_reason = reason
            save_with_event!("grant_boost")
          end

          boost
        end

        def revoke_boost!(boost)
          with_lock { expire_boosts!([boost], event: "revoke_boost") }
        end

        # Callers hold the lock on this limit
        def expire_boosts!(boosts_to_expire, event:)
          now = Time.current
          expired = boosts.map do |boost|
            boost.in?(boosts_to_expire) && boost.active?(now) ? boost.with(expires_at: now) : boost
          end
          return if expired == boosts

          self.boosts = expired
          save_with_event!(event)
        end

        # The boosts before and after one of this limit's versions
        def self.boost_changes(version)
          version.changeset.fetch("boosts", [[], []]).map do |boosts|
            Array(boosts).map { |boost| boost.is_a?(Boost) ? boost : Boost.parse(boost) }
          end
        end

        def self.current_window
          current_window_started_at..current_window_ended_at
        end

        def self.current_window_started_at = WINDOW_DURATION.ago

        def self.current_window_ended_at = Time.current

        private

        # Names the change in the limit's PaperTrail history
        def save_with_event!(event)
          self.paper_trail_event = event
          save!
        ensure
          self.paper_trail_event = nil
        end

        def user_is_admin
          return if user.admin?(override_pretend: true)

          errors.add(:user, "must be an admin")
        end

      end
    end
  end
end
