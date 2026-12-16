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

              # 2. Handle case where this user already approved this transfer
              #    for at least this amount; in this case, we auto-approve the
              #    attempt without using more of their limit.
              #
              #    Concurrent attempts by this user are serialized by the
              #    wrapping lock on their `limit` (`limit.with_lock`). Locking
              #    the previously approved attempts locks no rows when there
              #    are none, so it doesn't prevent races on its own.
              approved_amount_cents = previously_approved_attempts.lock.pluck(:attempted_amount_cents).max

              if approved_amount_cents.present? && attempted_amount_cents <= approved_amount_cents
                return self.result = :redundantly_approved
              end

              # 3. Based on the snapshot, find reasons to deny the attempt
              if request_context&.impersonated?
                return deny_for :impersonation
              end

              # If this user previously approved a smaller amount for this
              # transfer (e.g. the amount was increased after approval), only
              # the increase needs to fit in their remaining limit.
              #
              # The earlier approval counts even if it's older than the limit's
              # window. `Limit#used_amount_cents` only sees attempts inside the
              # window, so afterward the full new amount counts as used, not
              # just the increase. That errs toward less remaining limit.
              additional_amount_cents = attempted_amount_cents - approved_amount_cents.to_i
              if additional_amount_cents > current_limit_remaining_amount_cents
                return deny_for :insufficient_limit
              end

              # 4. Approve if no denial reasons were found
              self.result ||= :approved

              # 5. Pick the boosts it takes to cover what the usual limit
              #    can't. They're used up once the attempt is saved.
              @boosts_to_use = boosts_needed(additional_amount_cents)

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
          # the usual limit can't of the amount this attempt adds (only the
          # increase, when this user approved a smaller amount before). Each one
          # is used up whole.
          def boosts_needed(additional_amount_cents)
            usual_remaining_amount_cents = current_limit_remaining_amount_cents - current_limit_boost_amount_cents
            uncovered_amount_cents = additional_amount_cents - usual_remaining_amount_cents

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
