# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  {
    "auditor_or_reader?" => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor_or_reader?) }],
    "admin_or_member?"   => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_member?) }],
    "admin_or_manager?"  => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_manager?) }],
    "auditor?"           => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor?) }],
    "admin?"             => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin?) }],
  }.each do |rule, (helper_answer, rule_answer)|
    describe rule do
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like the helper for #{persona.to_s.tr("_", " ")}" do
          event = authz_org
          user = authz_user(persona, event)
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          expect(rule_answer.call(event, user)).to eq(helper.instance_exec(event, &helper_answer))
        end
      end
    end
  end

  # Reimbursement checks. Each persona asks about a report or expense someone
  # else filed; the views keep their checks on the report's state and creator.
  describe "reimbursement rules" do
    org = ->(event) { event }
    report = ->(event, state = "draft") { Reimbursement::Report.new(event:, user: FactoryBot.create(:user), aasm_state: state) }
    orgless_report = ->(_event) { report.call(nil) }
    submitted_report = ->(event) { report.call(event, "submitted") }
    requested_report = ->(event) { report.call(event, "reimbursement_requested") }
    expense = ->(event) { Reimbursement::Expense.new(report: FactoryBot.create(:reimbursement_report, event:)) }
    orgless_expense = ->(_event) { expense.call(nil) }

    [
      [EventPolicy, :skip_reimbursee_prefill?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :record_as_inviter?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :return_to_org_reimbursements?, org, ->(record) { admin_signed_in? || organizer_signed_in?(record) }],
      [EventPolicy, :view_org_nav_on_own_reports?, org, ->(_record) { auditor_signed_in? }],
      [Reimbursement::ReportPolicy, :review_report?, report, ->(record) { OrganizerPosition.role_at_least?(current_user, record.event, :manager) || admin_signed_in? }],
      [Reimbursement::ReportPolicy, :review_report?, orgless_report, ->(record) { OrganizerPosition.role_at_least?(current_user, record.event, :manager) || admin_signed_in? }, "with no org"],
      [Reimbursement::ReportPolicy, :skip_choosing_reviewer?, report, ->(record) { OrganizerPosition.role_at_least?(current_user, record.event, :manager) }],
      [Reimbursement::ReportPolicy, :use_hcb_review_controls?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :move_to_any_org?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :move_expenses_to_any_org?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :change_own_maximum_amount?, report, ->(_record) { current_user&.admin? || false }],
      [Reimbursement::ReportPolicy, :view_destroy_button?, report, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      [Reimbursement::ReportPolicy, :view_destroy_button?, orgless_report, ->(record) { organizer_signed_in?(record.event, as: :member) }, "with no org"],
      [Reimbursement::ReportPolicy, :view_settings_button?, report, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      [Reimbursement::ReportPolicy, :view_settings_button?, orgless_report, ->(record) { organizer_signed_in?(record.event, as: :member) }, "with no org"],
      [Reimbursement::ReportPolicy, :payout_methods?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :destroy?, submitted_report, ->(_record) { current_user&.admin? || false }, "on a submitted report"],
      [Reimbursement::ReportPolicy, :destroy?, requested_report, ->(_record) { current_user&.admin? || false }, "on a report sent to HCB for review"],
      [Reimbursement::ExpensePolicy, :review_expense?, expense, ->(record) { OrganizerPosition.role_at_least?(current_user, record.report.event, :manager) || admin_signed_in? }],
      [Reimbursement::ExpensePolicy, :review_expense?, orgless_expense, ->(record) { OrganizerPosition.role_at_least?(current_user, record.report.event, :manager) || admin_signed_in? }, "with no org"],
      [Reimbursement::ExpensePolicy, :admin_move?, expense, ->(_record) { admin_signed_in? }],
    ].each do |policy_class, rule, build_record, helper_answer, context|
      describe [policy_class.name, "##{rule}", (" #{context}" if context)].join do
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "answers like the helper for #{persona.to_s.tr("_", " ")}" do
            event = authz_org
            user = authz_user(persona, event)
            record = build_record.call(event)
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

            expect(policy_class.new(record, user:).apply(rule)).to eq(helper.instance_exec(record, &helper_answer))
          end
        end
      end
    end
  end
end
