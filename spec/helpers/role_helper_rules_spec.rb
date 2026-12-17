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

  # Admin tools, user admin, documents and the params only admins may set.
  # `|| false`: the old code answered nil (payout methods) or raised
  # (applications, impersonated logins in the activity feed) when signed out,
  # and all are only reached signed in.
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
    "StaffPolicy#view_impersonated_logins?"                  => [->(_event) { current_user&.auditor? || false }, ->(_event, user) { Authz.for(user).allowed_to?(:view_impersonated_logins?, :staff) }],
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

  # Their own "pretend not to be admin" setting, in UsersController#user_params,
  # asked about the account being changed: someone else's, and their own.
  describe "UserPolicy#change_pretend_is_not_admin?" do
    helper_answer = ->(account) { account == current_user && current_user.admin_override_pretend? }

    AuthorizationMatrix::PERSONAS.each do |persona|
      it "answers like the helper for #{persona.to_s.tr("_", " ")}" do
        user = authz_user(persona, authz_org)
        allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

        [create(:user), user].compact.each do |account|
          expect(UserPolicy.new(account, user:).apply(:change_pretend_is_not_admin?)).to eq(helper.instance_exec(account, &helper_answer))
        end
      end
    end
  end

  # Rules that read the signed-in session, asked on the persona's own session
  # and on one where an admin is impersonating them. Superadmins too, whom the
  # matrix has no persona for. `&.` and `|| false`: the security page's old
  # check raised when signed out, and it's only reached signed in.
  session_personas = AuthorizationMatrix::PERSONAS + %i[superadmin superadmin_pretending]

  {
    "UserPolicy#change_access_level?"                  => [-> { superadmin_signed_in? }, ->(user, user_session) { UserPolicy.new(create(:user), user:, user_session:).apply(:change_access_level?) }],
    "UserPolicy#lock_admin_accounts?"                  => [-> { superadmin_signed_in? }, ->(user, user_session) { UserPolicy.new(create(:user), user:, user_session:).apply(:lock_admin_accounts?) }],
    "UserPolicy#view_impersonated_sessions?"           => [
      -> { auditor_signed_in? || current_session&.impersonated? || false },
      ->(user, user_session) { UserPolicy.new(user || create(:user), user:, user_session:).apply(:view_impersonated_sessions?) },
    ],
    "Governance::Admin::Transfer::LimitPolicy#update?" => [
      -> { superadmin_signed_in? },
      ->(user, user_session) { Governance::Admin::Transfer::LimitPolicy.new(Governance::Admin::Transfer::Limit.new(user: create(:user)), user:, user_session:).apply(:update?) },
    ],
  }.each do |rule, (helper_answer, rule_answer)|
    describe rule do
      session_personas.each do |persona|
        (persona == :signed_out ? [false] : [false, true]).each do |impersonated|
          it "answers like the helper for #{persona.to_s.tr("_", " ")}#{", impersonated by an admin" if impersonated}" do
            user = authz_session_persona_user(persona)
            user_session = user && create(:user_session, user:, impersonated_by: (create(:user, :make_admin) if impersonated))
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user, current_session: user_session)

            expect(instance_exec(user, user_session, &rule_answer)).to eq(helper.instance_exec(&helper_answer))
          end
        end
      end
    end
  end

  def authz_session_persona_user(persona)
    case persona
    when :superadmin then create(:user, access_level: :superadmin)
    when :superadmin_pretending then create(:user, access_level: :superadmin, pretend_is_not_admin: true)
    else authz_user(persona, authz_org)
    end
  end
end
