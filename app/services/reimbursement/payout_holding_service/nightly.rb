# frozen_string_literal: true

module Reimbursement
  module PayoutHoldingService
    class Nightly
      def run
        clearinghouse = Event.find_by(id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
        Reimbursement::PayoutHolding.where(aasm_state: %w[settled retry_queued]).find_each(batch_size: 100) do |payout_holding|
          payout_holding.with_lock do
            next unless payout_holding.settled? || payout_holding.retry_queued?
            next if AdminMcp::DemoProvider.eligible?(payout_holding.report, Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY))

            payout_holding.mark_settled! if payout_holding.retry_queued?

            payout_method = payout_holding.report.payout_method&.details

            case payout_method
            when LegalEntity::PayoutMethod::Wire
              Rails.error.handle do
                wire = payout_method.create_transfer(
                  clearinghouse,
                  amount: payout_holding.amount_cents,
                  memo: "Reimbursement for #{payout_holding.report.name}.",
                  payment_for: "Reimbursement for #{payout_holding.report.name}.",
                  recipient_name: payout_holding.report.user.full_name,
                  recipient_email: payout_holding.report.user.email,
                  send_email_notification: false,
                  user: User.system_user,
                  currency: "USD",
                  purpose: :reimbursement
                )
                begin
                  wire.save!
                  wire.send_wire!
                rescue
                  wire.mark_rejected!
                  payout_holding.wire = wire
                  payout_holding.save!
                  payout_holding.mark_failed!
                  reason = "There was an error creating the wire transfer."
                  reason = wire.errors.full_messages.join(", ") if wire.errors.any?
                  ReimbursementMailer.with(
                    reimbursement_payout_holding: payout_holding,
                    reason:
                  ).wire_failed.deliver_later
                else
                  payout_holding.wire = wire
                  payout_holding.save!
                  payout_holding.mark_sent!
                end
              end
            when LegalEntity::PayoutMethod::Check
              Rails.error.handle do
                check = payout_method.create_transfer(
                  clearinghouse,
                  amount: payout_holding.amount_cents,
                  memo: "Reimbursement for #{payout_holding.report.name}.",
                  payment_for: "Reimbursement for #{payout_holding.report.name}.",
                  recipient_name: payout_holding.report.user.full_name,
                  recipient_email: payout_holding.report.user.email,
                  send_email_notification: false,
                  user: User.system_user
                )
                check.save!
                begin
                  check.send_check!
                  payout_holding.increase_check = check
                  payout_holding.save!
                  payout_holding.mark_sent!
                rescue => e
                  check.mark_rejected!(User.system_user)
                  payout_holding.increase_check = check
                  payout_holding.save!
                  payout_holding.mark_failed!
                  message = (e.response_body["message"] if e.respond_to?(:response_body) && e.response_body.is_a?(Hash)) || e.message
                  ReimbursementMailer.with(
                    reimbursement_payout_holding: payout_holding,
                    reason: message
                  ).check_failed.deliver_later
                end
              end
            when LegalEntity::PayoutMethod::AchTransfer
              Rails.error.handle do
                ach_transfer = payout_method.create_transfer(
                  clearinghouse,
                  amount: payout_holding.amount_cents,
                  payment_for: "Reimbursement for #{payout_holding.report.name}.",
                  recipient_name: payout_holding.report.user.full_name,
                  recipient_email: payout_holding.report.user.email,
                  send_email_notification: false,
                  user: User.system_user,
                  company_entry_description: "REIMBURSE"
                )
                ach_transfer.save!
                begin
                  ach_transfer.approve!(User.system_user)
                rescue
                  ach_transfer.mark_rejected!(User.system_user)
                  payout_holding.ach_transfer = ach_transfer
                  payout_holding.save!
                  payout_holding.mark_failed!
                  ReimbursementMailer.with(
                    reimbursement_payout_holding: payout_holding,
                    reason: "Your routing number / account number was invalid."
                  ).ach_failed.deliver_later
                else
                  payout_holding.ach_transfer = ach_transfer
                  payout_holding.save!
                  payout_holding.mark_sent!
                end
              end
            when LegalEntity::PayoutMethod::WiseTransfer
              if payout_holding.created_at < 20.minutes.ago
                Rails.error.unexpected "🚨 WiseTransfer payout holding (#{payout_holding.id}) created more than 20 minutes ago but still unsent."
              end
            else
              # Reported rather than raised so one holding with a missing or
              # unexpected payout method doesn't abort the batch for everyone else.
              Rails.error.handle do
                raise ArgumentError, "🚨⚠️ unsupported payout method for payout holding #{payout_holding.id}!"
              end
            end
          end
        end

      end

    end
  end
end
