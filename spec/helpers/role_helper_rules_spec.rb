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

  # Admin tools, user admin, documents and the params only admins may set.
  # `|| false`: the old code answered nil (payout methods) or raised
  # (applications) when signed out, and both are only reached signed in.
  {
    "UserPolicy#change_admin_settings?"                      => [->(_event) { admin_signed_in? }, ->(_event, user) { UserPolicy.new(create(:user), user:).apply(:change_admin_settings?) }],
    "UserPolicy#impersonate?"                                => [->(_event) { admin_signed_in? }, ->(_event, user) { UserPolicy.new(create(:user), user:).apply(:impersonate?) }],
    "UserPolicy#skip_phone_change_limit?"                    => [->(_event) { admin_signed_in? }, ->(_event, user) { UserPolicy.new(create(:user), user:).apply(:skip_phone_change_limit?) }],
    "UserPolicy#suppress_card_locking?"                      => [->(_event) { admin_signed_in? }, ->(_event, user) { UserPolicy.new(create(:user), user:).apply(:suppress_card_locking?) }],
    "DocumentPolicy#show?"                                   => [->(_event) { auditor_signed_in? }, ->(event, user) { DocumentPolicy.new(Document.new(event:), user:).apply(:show?) }],
    "DocumentPolicy#view_actions?"                           => [->(_event) { auditor_signed_in? }, ->(event, user) { DocumentPolicy.new(Document.new(event:), user:).apply(:view_actions?) }],
    "DocumentPolicy#open_common_document_page?"              => [->(_event) { admin_signed_in? }, ->(_event, user) { DocumentPolicy.new(Document.new, user:).apply(:open_common_document_page?) }],
    "DocumentPolicy#create?"                                 => [->(_event) { admin_signed_in? }, ->(_event, user) { DocumentPolicy.new(Document, user:).apply(:create?) }],
    "EventPolicy#change_admin_settings?"                     => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:change_admin_settings?) }],
    "EventPolicy#toggle_event_tag?"                          => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:toggle_event_tag?) }],
    "EventPolicy#approve_or_reject?"                         => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:approve_or_reject?) }],
    "EventPolicy#create?"                                    => [->(_event) { admin_signed_in? }, ->(_event, user) { EventPolicy.new(Event, user:).apply(:create?) }],
    "StaffPolicy#toggle_any_feature_flag?"                   => [->(_event) { admin_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:toggle_any_feature_flag?) }],
    "EmployeePolicy#return_to_admin_list?"                   => [->(_event) { admin_signed_in? }, ->(event, user) { EmployeePolicy.new(Employee.new(event:), user:).apply(:return_to_admin_list?) }],
    "LegalEntityPolicy#manage_anyones_payout_methods?"       => [->(_event) { current_user&.admin? || false }, ->(_event, user) { LegalEntityPolicy.new(LegalEntity, user:).apply(:manage_anyones_payout_methods?) }],
    "Event::ApplicationPolicy#open_steps_in_any_state?"      => [->(_event) { current_user&.auditor? || false }, ->(_event, user) { Event::ApplicationPolicy.new(Event::Application.new, user:).apply(:open_steps_in_any_state?) }],
    "Tax::FormPolicy#import_from_tax1099?"                   => [->(_event) { admin_signed_in? }, ->(_event, user) { Tax::FormPolicy.new(Tax::Form, user:).apply(:import_from_tax1099?) }],
    "CanonicalPendingTransactionPolicy#permitted_attributes" => [
      # CanonicalPendingTransactionsController#canonical_pending_transaction_params before it asked the policy.
      ->(_event) { admin_signed_in? ? [:fronted, :fee_waived] : [] },
      ->(_event, user) { CanonicalPendingTransactionPolicy.new(CanonicalPendingTransaction.new, user:).permitted_attributes },
    ],
  }.each do |rule, (helper_answer, rule_answer)|
    describe rule do
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like the helper for #{persona.to_s.tr("_", " ")}" do
          event = authz_org
          user = authz_user(persona, event)
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          expect(instance_exec(event, user, &rule_answer)).to eq(helper.instance_exec(event, &helper_answer))
        end
      end
    end
  end
end
