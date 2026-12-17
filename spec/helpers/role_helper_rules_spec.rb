# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  {
    "auditor_or_reader?"                             => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor_or_reader?) }],
    "admin_or_member?"                               => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_member?) }],
    "admin_or_manager?"                              => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_manager?) }],
    "auditor?"                                       => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor?) }],
    "admin?"                                         => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin?) }],
    "EventPolicy#view_as_team?"                      => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_as_team?) }],
    "EventPolicy#link_to_team_pages?"                => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_to_team_pages?) }],
    "EventPolicy#subscribe_to_updates?"              => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:subscribe_to_updates?) }],
    "EventPolicy#sort_tables?"                       => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:sort_tables?) }],
    "EventPolicy#filter_by_tag?"                     => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:filter_by_tag?) }],
    "EventPolicy#link_from_breadcrumb?"              => [->(event) { organizer_signed_in?(event, as: :reader) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_from_breadcrumb?) }],
    "EventPolicy#view_quick_actions?"                => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_quick_actions?) }],
    "StaffPolicy#view_admin_dock_items?"             => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_dock_items?) }],
    "StaffPolicy#view_admin_tools?"                  => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_tools?) }],
    "StaffPolicy#view_admin_tools_while_pretending?" => [->(_event) { signed_in? && current_user.admin_override_pretend? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_tools_while_pretending?) }],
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
end
