# frozen_string_literal: true

module McpService
  module Tools
    class ListReimbursementReports < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100
      SCOPES = %w[mine organization to_review].freeze
      STATUSES = Reimbursement::Report.aasm.states.map { |state| state.name.to_s }.freeze

      tool_name "list_reimbursement_reports"
      title "List reimbursement reports"
      description <<~DESCRIPTION.squish
        Lists reimbursement reports, newest first. `scope` picks which: mine (your own reports, the ones that pay you back),
        organization (the reports in organization_id, whose team you need to be on), or to_review (other people's submitted
        reports waiting on your review: assigned to you, or with no reviewer in an organization whose reports you review).
        Without scope, it's organization when organization_id is given, and mine when it isn't.
        mine and to_review cover all organizations, or only organization_id when it's given.
        A report moves through these statuses: draft (being written), submitted (waiting for the organization's review),
        reimbursement_requested (approved by the organization, waiting for HCB's review), reimbursement_approved
        (approved by HCB), reimbursed (HCB has started the payout), rejected, and reversed (a payout that was sent back).
        status_label is how HCB shows the status. A reimbursed report's money has only been sent once its status_label is Reimbursed:
        In Transit means it hasn't been yet, and ⚠️ Processing that the payout failed. reimbursed_at is when the payout started. Amounts are in cents, in the report's currency: amount_cents is
        the total of the report's expenses, not counting fees, or on a reimbursement_requested, reimbursement_approved
        or reimbursed report, what its approved expenses come to, capped at maximum_amount_cents if there is one and the report is in USD.
        Use get_reimbursement_report for a report's expenses. Page through results with `offset`.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations. Required for the organization scope; narrows the others to that organization." },
          scope: { type: "string", enum: SCOPES, description: "Which reports to list (see the tool description). Default: organization with organization_id, mine without it." },
          status: { type: "string", enum: STATUSES, description: "Only list reports with this status. With the to_review scope, only submitted works." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id: nil, scope: nil, status: nil, limit: DEFAULT_LIMIT, offset: 0)
          event = find_organization!(organization_id) if organization_id.present?
          scope ||= event ? "organization" : "mine"

          reports = reports_in_scope(context, scope, event, status)
          reports = reports.where(event:) if event
          reports = reports.where(aasm_state: status) if status.present?

          page = reports.includes(:event, :user, :reviewer, :payout_holding)
                        .order(created_at: :desc, id: :desc)
                        .offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit
          page = page.first(limit)

          amounts = Reimbursement::Report.amount_cents_by_id(Reimbursement::Report.where(id: page.map(&:id)))

          {
            organization: (Serializer.organization(event) if scope == "organization"),
            reimbursement_reports: page.map { |report| Serializer.reimbursement_report(report, amount_cents: amounts.fetch(report.id, 0)) },
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

        # Only reports that ReportPolicy#show? allows, so no page comes up short.
        def reports_in_scope(context, scope, event, status)
          case scope
          when "mine"
            # show? always allows a report's creator.
            context.user.reimbursement_reports
          when "organization"
            raise InvalidArgument, "The organization scope needs an organization_id." if event.nil?

            # As the organization's reimbursements page (EventsController#reimbursements)
            # authorizes it, and lists the same reports. Everyone this allows is a
            # reader of the organization, whom show? allows.
            context.authorize!(event, :reimbursements?)
            event.reimbursement_reports.visible
          when "to_review"
            raise InvalidArgument, "Reports to review are always submitted; leave out status, or use \"submitted\"." if status.present? && status != "submitted"

            # The reports My reimbursements (MyController#reimbursements) lists for
            # review. A reviewer who has left the organization is still assigned to
            # its reports, but can't see them.
            reports = Reimbursement::Report.to_review(context.user).includes(:event)
            Reimbursement::Report.where(id: reports.select { |report| context.allowed_to?(report, :show?) }.map(&:id))
          end
        end

      end

    end
  end
end
