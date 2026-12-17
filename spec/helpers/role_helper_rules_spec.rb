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
    "StaffPolicy#read?"  => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:read?) }],
    "StaffPolicy#write?" => [->(_event) { admin_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:write?) }],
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

  # The team page, its member cards and rows, pending invites and the invite form.
  {
    "EventPolicy#view_member_emails?"                    => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_member_emails?) }],
    "EventPolicy#search_by_email?"                       => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:search_by_email?) }],
    "EventPolicy#view_contact_email?"                    => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_contact_email?) }],
    "OrganizerPositionPolicy#view_email?"                => [->(event) { organizer_signed_in?(event) }, ->(event, user) { OrganizerPositionPolicy.new(OrganizerPosition.new(event:), user:).apply(:view_email?) }],
    "OrganizerPositionPolicy#view_actions?"              => [->(event) { organizer_signed_in?(event) }, ->(event, user) { OrganizerPositionPolicy.new(OrganizerPosition.new(event:), user:).apply(:view_actions?) }],
    "OrganizerPositionPolicy#view_phone?"                => [->(_event) { auditor_signed_in? }, ->(event, user) { OrganizerPositionPolicy.new(OrganizerPosition.new(event:), user:).apply(:view_phone?) }],
    "OrganizerPositionPolicy#view_last_active?"          => [->(_event) { auditor_signed_in? }, ->(event, user) { OrganizerPositionPolicy.new(OrganizerPosition.new(event:), user:).apply(:view_last_active?) }],
    "OrganizerPositionPolicy#manage_contract?"           => [->(_event) { admin_signed_in? }, ->(event, user) { OrganizerPositionPolicy.new(OrganizerPosition.new(event:), user:).apply(:manage_contract?) }],
    "OrganizerPositionInvitePolicy#view_email?"          => [->(event) { organizer_signed_in?(event) }, ->(event, user) { OrganizerPositionInvitePolicy.new(OrganizerPositionInvite.new(event:), user:).apply(:view_email?) }],
    "OrganizerPositionInvitePolicy#view_actions?"        => [->(event) { organizer_signed_in?(event) }, ->(event, user) { OrganizerPositionInvitePolicy.new(OrganizerPositionInvite.new(event:), user:).apply(:view_actions?) }],
    "OrganizerPositionInvitePolicy#manage_contract?"     => [->(_event) { admin_signed_in? }, ->(event, user) { OrganizerPositionInvitePolicy.new(OrganizerPositionInvite.new(event:), user:).apply(:manage_contract?) }],
    "UserPolicy#admin_details?"                          => [->(_event) { auditor_signed_in? }, ->(_event, user) { UserPolicy.new(create(:user), user:).apply(:admin_details?) }],
    "UserPolicy#impersonate?"                            => [->(_event) { admin_signed_in? }, ->(_event, user) { UserPolicy.new(create(:user), user:).apply(:impersonate?) }],
    "OrganizerPositionDeletionRequestPolicy#show?"       => [->(_event) { auditor_signed_in? }, ->(_event, user) { OrganizerPositionDeletionRequestPolicy.new(OrganizerPositionDeletionRequest.new, user:).apply(:show?) }],
    "OrganizerPositionInvitePolicy#permitted_attributes" => [
      # OrganizerPositionInvitesController#invite_params before it asked the policy.
      ->(_event) { [:email, :role, :enable_controls, :initial_control_allowance_amount] + (admin_signed_in? ? [:cosigner_email, :include_videos, :is_signee] : []) },
      ->(_event, user) { OrganizerPositionInvitePolicy.new(OrganizerPositionInvite, user:).permitted_attributes },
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

  describe "GSuiteAccountPolicy#view_backup_email?" do
    {
      "someone else's backup email" => ->(_user) { "someone@example.com" },
      "their own backup email"      => ->(user) { user&.email },
      "no backup email"             => ->(_user) { nil },
    }.each do |case_name, backup_email|
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like before for #{persona.to_s.tr("_", " ")} with #{case_name}" do
          event = authz_org
          user = authz_user(persona, event)
          account = create(:g_suite_account, g_suite: create(:g_suite, event:))
          account.update_column(:backup_email, backup_email.call(user))
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          old_answer = helper.auditor_signed_in? || account.backup_email == helper.current_user&.email
          expect(GSuiteAccountPolicy.new(account, user:).apply(:view_backup_email?)).to eq(old_answer)
        end
      end
    end
  end
end
