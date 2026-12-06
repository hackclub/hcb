# frozen_string_literal: true

module Governance
  module Admin
    module Transfer
      class ApprovalAttempt
        module Reporting
          extend ActiveSupport::Concern

          LARGE_TRANSFER_AMOUNT_CENTS = 250_000_00
          LARGE_TRANSFER_SHARE_OF_LIMIT = 0.5

          included do
            after_create_commit :report_denial, if: :denied?
            after_create_commit :report_large_approval, if: :large_approval?
          end

          def large_approval?
            approved? && (over_large_transfer_amount? || over_large_share_of_limit?)
          end

          def over_large_transfer_amount?
            attempted_amount_cents > LARGE_TRANSFER_AMOUNT_CENTS
          end

          def over_large_share_of_limit?
            attempted_amount_cents > current_limit_amount_cents * LARGE_TRANSFER_SHARE_OF_LIMIT
          end

          private

          def report_denial
            ApprovalAttemptMailer.with(approval_attempt: self).report_denial.deliver_later
          end

          def report_large_approval
            ApprovalAttemptMailer.with(approval_attempt: self).report_large_approval.deliver_later
          end
        end

      end
    end
  end
end
