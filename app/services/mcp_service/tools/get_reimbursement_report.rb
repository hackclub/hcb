# frozen_string_literal: true

module McpService
  module Tools
    class GetReimbursementReport < Base
      tool_name "get_reimbursement_report"
      title "Get reimbursement report"
      description <<~DESCRIPTION.squish
        Gets one reimbursement report by its ID (rmr_...), from list_reimbursement_reports, with its expenses.
        Amounts are in cents, in the report's currency (a fee expense is always in USD).
        amount_cents is the total of the report's expenses, or on a reimbursement_requested, reimbursement_approved or reimbursed report,
        amount_to_reimburse_cents: what the approved expenses come to, capped at maximum_amount_cents if there is one and the report is in USD.
        Neither counts fee expenses.
        See list_reimbursement_reports for what status and status_label mean; a reimbursed report's money may not have been sent yet.
        An expense's status is pending, approved, or rejected (any expense on a rejected report, or one never approved on a report that's closed);
        miles is set for mileage expenses, whose amount is the miles at HCB's mileage rate.
      DESCRIPTION
      input_schema(
        properties: {
          report_id: { type: "string", description: "The report's ID (rmr_...). The ID in a report's URL also works." }
        },
        required: ["report_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, report_id:)
          report = find_report!(report_id)
          context.authorize!(report, :show?)

          expenses = report.expenses.includes(:receipts).order(:created_at, :id).to_a
          amount_to_reimburse_cents = report.amount_to_reimburse_cents

          Serializer.reimbursement_report(report, amount_cents: report.amount_cents).merge(
            amount_to_reimburse_cents:,
            amount_to_reimburse: Serializer.money(amount_to_reimburse_cents, report.currency),
            expenses: expenses.map { |expense| Serializer.reimbursement_expense(expense) }
          )
        end

        # Reports are shown by their hashid in URLs (Report#to_param).
        def find_report!(id)
          Reimbursement::Report.find_by_public_id(id) || Reimbursement::Report.find_by_hashid!(id)
        end

      end

    end
  end
end
