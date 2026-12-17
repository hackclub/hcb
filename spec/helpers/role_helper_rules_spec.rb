# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  {
    "auditor_or_reader?"                 => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor_or_reader?) }],
    "admin_or_member?"                   => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_member?) }],
    "admin_or_manager?"                  => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_manager?) }],
    "auditor?"                           => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor?) }],
    "admin?"                             => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin?) }],
    "EventPolicy#view_as_team?"          => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_as_team?) }],
    "EventPolicy#link_to_team_pages?"    => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_to_team_pages?) }],
    "EventPolicy#subscribe_to_updates?"  => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:subscribe_to_updates?) }],
    "EventPolicy#sort_tables?"           => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:sort_tables?) }],
    "EventPolicy#filter_by_tag?"         => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:filter_by_tag?) }],
    "EventPolicy#link_from_breadcrumb?"  => [->(event) { organizer_signed_in?(event, as: :reader) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_from_breadcrumb?) }],
    "EventPolicy#view_quick_actions?"    => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_quick_actions?) }],
    "StaffPolicy#view_admin_dock_items?" => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_dock_items?) }],
  }.merge(
    %i[view_org_nav? link_transactions? view_unpin_button? view_announcement_drafts? view_followers? view_get_started_guides?
       view_scoped_tags? view_private_sub_organizations? view_team_ledger?].to_h do |rule_name|
      ["EventPolicy##{rule_name}", [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(rule_name) }]]
    end,
    "EventPolicy#manage_reimbursements?"              => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:manage_reimbursements?) }],
    "Payroll::PositionPolicy#view_contract_document?" => [->(_event) { auditor_signed_in? }, ->(event, user) { Payroll::PositionPolicy.new(Payroll::Position.new(event:), user:).apply(:view_contract_document?) }],
  ).merge(
    {
      view_publish_button?: :publish?,
      view_edit_button?: :edit?,
      view_destroy_button?: :destroy?,
    }.to_h do |rule_name, button_rule|
      [
        "AnnouncementPolicy##{rule_name}",
        [
          ->(event) { AnnouncementPolicy.new(Announcement.new(event:, author: current_user), user: current_user).apply(button_rule) || auditor_signed_in? },
          ->(event, user) { AnnouncementPolicy.new(Announcement.new(event:, author: user), user:).apply(rule_name) },
        ]
      ]
    end
  ).each do |rule, (helper_answer, rule_answer)|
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

  # EventsController#promotions asked OrganizerPosition.role_at_least? for these.
  {
    "EventPolicy#claim_manager_perks?" => [:claim_manager_perks?, :manager],
    "EventPolicy#claim_member_perks?"  => [:claim_member_perks?, :member],
  }.each do |rule, (rule_name, role)|
    describe rule do
      {
        "an org with promotions"    => -> { authz_org },
        "a demo org"                => -> { authz_org(:demo_mode) },
        "a plan without promotions" => -> { authz_org(plan_type: Event::Plan::HackClubAffiliate) },
      }.each do |org_name, build_org|
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "answers like before for #{persona.to_s.tr("_", " ")} on #{org_name}" do
            event = instance_exec(&build_org)
            user = authz_user(persona, event)
            old_answer = OrganizerPosition.role_at_least?(user, event, role) && !event.demo_mode? && event.plan.promotions_enabled?

            expect(EventPolicy.new(event, user:).apply(rule_name)).to eq(old_answer)
          end
        end
      end
    end
  end

  it "has an org with promotions where managers get perks" do
    event = authz_org
    expect(EventPolicy.new(event, user: authz_user(:manager, event)).apply(:claim_manager_perks?)).to be(true)
  end
end
