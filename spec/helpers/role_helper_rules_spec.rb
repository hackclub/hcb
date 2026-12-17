# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  {
    "auditor_or_reader?"                          => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor_or_reader?) }],
    "admin_or_member?"                            => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_member?) }],
    "admin_or_manager?"                           => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_manager?) }],
    "auditor?"                                    => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor?) }],
    "admin?"                                      => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin?) }],
    "EventPolicy#view_as_team?"                   => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_as_team?) }],
    "EventPolicy#link_to_team_pages?"             => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_to_team_pages?) }],
    "EventPolicy#subscribe_to_updates?"           => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:subscribe_to_updates?) }],
    "EventPolicy#sort_tables?"                    => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:sort_tables?) }],
    "EventPolicy#filter_by_tag?"                  => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:filter_by_tag?) }],
    "EventPolicy#link_from_breadcrumb?"           => [->(event) { organizer_signed_in?(event, as: :reader) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_from_breadcrumb?) }],
    "EventPolicy#view_quick_actions?"             => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_quick_actions?) }],
    "StaffPolicy#view_admin_dock_items?"          => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_dock_items?) }],
    "EventPolicy#view_admin_settings?"            => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_admin_settings?) }],
    "EventPolicy#filter_active_teenagers?"        => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:filter_active_teenagers?) }],
    "EventPolicy#view_running_balances?"          => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_running_balances?) }],
    "EventPolicy#order_transactions?"             => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:order_transactions?) }],
    "EventPolicy#view_transactions_list_as_page?" => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_transactions_list_as_page?) }],
    "EventPolicy#list_every_organization?"        => [->(_event) { auditor_signed_in? }, ->(_event, user) { EventPolicy.new(Event, user:).apply(:list_every_organization?) }],
    "EventPolicy#view_money_printer_names?"       => [->(_event) { auditor_signed_in? }, ->(_event, user) { EventPolicy.new(Event, user:).apply(:view_money_printer_names?) }],
    "LedgerPolicy#run_raw_query?"                 => [->(_event) { auditor_signed_in? }, ->(event, user) { LedgerPolicy.new(event.ledger, user:).apply(:run_raw_query?) }],
    "ReceiptPolicy#attach_csv?"                   => [->(_event) { auditor_signed_in? }, ->(_event, user) { ReceiptPolicy.new(Receipt, user:).apply(:attach_csv?) }],
    "UserPolicy#view_admin_menu?"                 => [->(_event) { auditor_signed_in? }, ->(_event, user) { UserPolicy.new(FactoryBot.create(:user), user:).apply(:view_admin_menu?) }],
    "UserPolicy#view_anyones_wrapped?"            => [->(_event) { auditor_signed_in? }, ->(_event, user) { UserPolicy.new(User, user:).apply(:view_anyones_wrapped?) }],
    "SponsorPolicy#choose_organization?"          => [->(_event) { auditor_signed_in? }, ->(_event, user) { SponsorPolicy.new(Sponsor, user:).apply(:choose_organization?) }],
    "StaffPolicy#view_admin_sidebar?"             => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_sidebar?) }],
    "StaffPolicy#view_admin_pins?"                => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_pins?) }],
    "StaffPolicy#view_home_admin_tools?"          => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_home_admin_tools?) }],
    "StaffPolicy#use_admin_commands?"             => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:use_admin_commands?) }],
    "StaffPolicy#view_everyones_activity?"        => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_everyones_activity?) }],
    "StaffPolicy#view_record_ids?"                => [->(_event) { admin_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_record_ids?) }],
    "StaffPolicy#open_admin_pages?"               => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:open_admin_pages?) }],
    "StaffPolicy#look_up_organizations_by_id?"    => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:look_up_organizations_by_id?) }],
    "StaffPolicy#use_mini_profiler?"              => [->(_event) { current_user&.auditor? || false }, ->(_event, user) { Authz.for(user).allowed_to?(:use_mini_profiler?, :staff) }],
    "StaffPolicy#view_page_load_stats?"           => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_page_load_stats?) }],
    "StaffPolicy#audit_console_sessions?"         => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:audit_console_sessions?) }],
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
