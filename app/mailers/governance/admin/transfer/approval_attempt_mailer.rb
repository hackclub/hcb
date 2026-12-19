# frozen_string_literal: true

module Governance
  module Admin
    module Transfer
      class ApprovalAttemptMailer < ApplicationMailer
        REPORT_RECIPIENTS = [
          HackClub::UserIds::GARY,
          HackClub::UserIds::MELANIE,
          HackClub::UserIds::LUCY,
        ].freeze

        LARGE_APPROVAL_RECIPIENTS = [
          HackClub::UserIds::GARY,
          HackClub::UserIds::MELANIE,
        ].freeze

        before_action :set_approval_attempt

        def report_denial
          impersonation_snippet = if @approval_attempt.impersonated?
                                    "#{@approval_attempt.impersonator.name} impersonating "
                                  end

          mail to: recipients(REPORT_RECIPIENTS),
               cc: @approval_attempt.user.email_address_with_name,
               subject: "[HCB] Admin Transfer Denied: #{impersonation_snippet}#{@approval_attempt.user.name} for #{@approval_attempt.attempted_amount.format}"
        end

        def report_large_approval
          mail to: recipients(LARGE_APPROVAL_RECIPIENTS),
               subject: "[HCB] Large Admin Transfer Approved: #{@approval_attempt.user.name} approved #{@approval_attempt.attempted_amount.format}"
        end

        private

        def recipients(public_ids)
          public_ids.filter_map do |public_id|
            User.find_by_public_id(public_id)&.email_address_with_name
          end
        end

        def set_approval_attempt = @approval_attempt = params[:approval_attempt]

      end
    end
  end
end
