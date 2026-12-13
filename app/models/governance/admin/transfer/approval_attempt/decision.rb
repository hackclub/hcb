# frozen_string_literal: true

module Governance
  module Admin
    module Transfer
      class ApprovalAttempt
        module Decision
          extend ActiveSupport::Concern

          included do

            # Calls to this method should be wrapped in a lock on the associated
            # limit to prevent race conditions.
            def make_decision
              raise ActiveRecord::RecordInvalid.new("This approval attempt already has a result") unless result.nil?

              # 1. Take a snapshot of the limit right before the decision
              snapshot_limit

              # 2. Handle case where transfer was previously successfully
              #    approved by this user; in this case, we auto-approve the
              #    attempt.
              #
              #    We use pessimistic locking here to prevent race conditions.
              #    If there isn't a previously approved attempt, it is nil and
              #    the `if` condition is skipped. If there was a previously
              #    approved attempt and the lock is acquired, then it returns
              #    the record which is truthy.
              #    The lock on `previously_approved_attempt` is held until the
              #    wrapping transaction on the `limit` is committed (`limit.with_lock`).
              if previously_approved_attempt&.lock!
                return self.result = :redundantly_approved
              end

              # 3. Based on the snapshot, find reasons to deny the attempt
              if request_context&.impersonated?
                return deny_for :impersonation
              end

              if attempted_amount_cents > current_limit_remaining_amount_cents
                return deny_for :insufficient_limit
              end

              # 4. Approve if no denial reasons were found
              self.result ||= :approved

              # 5. Pick the boosts it takes to cover what the usual limit
              #    can't. They're used up once the attempt is saved.
              @boosts_to_use = boosts_needed

              self.result
            end

            after_create :use_boosts, if: -> { approved? && @boosts_to_use.present? }

          end

          def deny_for(denial_reason)
            self.result = :denied
            self.denial_reason = denial_reason

            self.result # return result
          end

          private

          # The snapshotted boosts that expire soonest, until they cover what
          # the usual limit can't. Each one is used up whole.
          def boosts_needed
            usual_remaining_amount_cents = current_limit_remaining_amount_cents - current_limit_boost_amount_cents
            uncovered_amount_cents = attempted_amount_cents - usual_remaining_amount_cents

            current_limit_boosts.take_while do |boost|
              next false unless uncovered_amount_cents.positive?

              uncovered_amount_cents -= boost.amount_cents
            end
          end

          # Runs in the transaction that saves the attempt, under the same lock
          # on the limit as `make_decision`
          def use_boosts
            limit.expire_boosts!(@boosts_to_use, event: "use_boost")
          end
        end

      end
    end
  end
end
