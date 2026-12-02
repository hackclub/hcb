# frozen_string_literal: true

# == Schema Information
#
# Table name: governance_admin_transfer_limits
#
#  id           :bigint           not null, primary key
#  amount_cents :integer          not null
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

        has_many :boosts,
                 class_name: "Governance::Admin::Transfer::Limit::Boost",
                 foreign_key: "governance_admin_transfer_limit_id",
                 inverse_of: :limit

        monetize :amount_cents
        validates :amount_cents, presence: true, numericality: { greater_than_or_equal_to: 0 }

        validates :user, uniqueness: true
        validate :user_is_admin, on: :create

        # How much of the usual limit approvals in the current window have used.
        # The parts of those approvals that boosts paid for don't count, so a
        # boost expiring or being revoked after it's used doesn't eat into the
        # usual limit.
        monetize def used_amount_cents
          approved = approval_attempts.approved.where(created_at: self.class.current_window)

          approved.sum(:attempted_amount_cents) - Boost::Usage.where(approval_attempt: approved).sum(:amount_cents)
        end

        # Never negative, even if the usual limit was lowered after it was used.
        monetize def usual_remaining_amount_cents = [amount_cents - used_amount_cents, 0].max

        # What's left of the boosts that haven't expired. Each boost can only be
        # used once.
        monetize def boost_amount_cents
          active = boosts.active

          active.sum(:amount_cents) - Boost::Usage.where(boost: active).sum(:amount_cents)
        end

        monetize def effective_amount_cents = amount_cents + boost_amount_cents

        monetize def remaining_amount_cents = usual_remaining_amount_cents + boost_amount_cents

        def self.current_window
          current_window_started_at..current_window_ended_at
        end

        def self.current_window_started_at = WINDOW_DURATION.ago

        def self.current_window_ended_at = Time.current

        private

        def user_is_admin
          return if user.admin?(override_pretend: true)

          errors.add(:user, "must be an admin")
        end

      end
    end
  end
end
