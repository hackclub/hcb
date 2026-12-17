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

  # The rest of the org pages. Each persona asks about a record on the test
  # org; the views keep their other checks.
  describe "org page rules" do
    org = ->(event) { event }
    no_org = ->(_event) { nil }
    announcement = ->(event) { Announcement.new(event:) }
    g_suite = ->(event) { GSuite.new(event:) }
    g_suite_account = ->(event) { GSuiteAccount.new(g_suite: GSuite.new(event:)).tap { it.association(:event).target = event } }

    [
      # Auditors now see Hack Club HQ's totals, money flow and yearly insights,
      # like the rest of an org's data.
      [EventPolicy, :view_full_history?, org, ->(record) { OrganizerPosition.role_at_least?(current_user, record, :reader) || auditor_signed_in? }],
      [EventPolicy, :view_create_announcement_button?, org, ->(record) { organizer_signed_in?(record, as: :member) }],
      [EventPolicy, :view_order_card_button?, org, ->(record) { organizer_signed_in?(record, as: :member) }],
      [EventPolicy, :view_send_invoice_button?, org, ->(record) { organizer_signed_in?(record, as: :member) }],
      [EventPolicy, :submit_invoice_form?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :reset_donation_goal?, org, ->(record) { organizer_signed_in?(record, as: :manager) }],
      [EventPolicy, :view_own_name_on_comments?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :view_own_name_on_comments?, no_org, ->(record) { organizer_signed_in?(record) }, "with no org"],
      [AnnouncementPolicy, :view_actions?, announcement, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      [GSuitePolicy, :view_accounts?, g_suite, ->(record) { organizer_signed_in?(record.event) }],
      [GSuitePolicy, :view_verification_key?, g_suite, ->(record) { organizer_signed_in?(record.event) }],
      [GSuiteAccountPolicy, :view_reset_and_suspend_links?, g_suite_account, ->(record) { organizer_signed_in?(record.g_suite.event) }],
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
