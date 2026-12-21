# frozen_string_literal: true

module McpService
  module Tools
    class ListReimbursementReports < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100
      STATUSES = Reimbursement::Report.aasm.states.map { |state| state.name.to_s }.freeze

      tool_name "list_reimbursement_reports"
      title "List reimbursement reports"
      description <<~DESCRIPTION.squish
        Lists reimbursement reports, newest first. Without organization_id, lists the reports you created,
        across all organizations. With organization_id, lists that organization's reports (you need to be on its team).
        A report moves through these statuses: draft (being written), submitted (waiting for the organization's review),
        reimbursement_requested (approved by the organization, waiting for HCB's review), reimbursement_approved
        (approved by HCB), reimbursed (paid out), rejected, and reversed (a payout that was sent back).
        status_label is how HCB shows the status. Amounts are in cents, in the report's currency: amount_cents is
        the total of the report's expenses, or once the organization has approved it, what will be (or was) paid.
        Use get_reimbursement_report for a report's expenses. Page through results with `offset`.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations. Leave out to list the reports you created." },
          status: { type: "string", enum: STATUSES, description: "Only list reports with this status." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id: nil, status: nil, limit: DEFAULT_LIMIT, offset: 0)
          if organization_id.present?
            event = find_organization!(organization_id)
            # As the organization's reimbursements page (EventsController#reimbursements)
            # authorizes it, and lists the same reports.
            context.authorize!(event, :reimbursements?)
            reports = event.reimbursement_reports.visible
          else
            reports = context.user.reimbursement_reports
          end

          reports = reports.where(aasm_state: status) if status.present?

          page = reports.includes(:event, :user, :reviewer, :payout_holding)
                        .order(created_at: :desc, id: :desc)
                        .offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit
          page = page.first(limit)

          visible = page.select { |report| context.allowed_to?(report, :show?) }
          amounts = Reimbursement::Report.amount_cents_by_id(Reimbursement::Report.where(id: visible.map(&:id)))

          {
            organization: (Serializer.organization(event) if event),
            reimbursement_reports: visible.map { |report| Serializer.reimbursement_report(report, amount_cents: amounts.fetch(report.id, 0)) },
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

      end

    end
  end
end
