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

  # The transfer form, its org search, sending a transfer and the transfer
  # page. A transfer from the test org, or the Disbursement class where the
  # site has no transfer. The page's org is the receiving org (@event is
  # @disbursement.event).
  {
    "DisbursementPolicy#choose_any_organization?"      => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:choose_any_organization?) }],
    "DisbursementPolicy#search_organizations_by_id?"   => [->(_event) { admin_signed_in? }, ->(_event, user) { DisbursementPolicy.new(Disbursement, user:).apply(:search_organizations_by_id?) }],
    "DisbursementPolicy#view_all_balances?"            => [->(_event) { admin_signed_in? }, ->(_event, user) { DisbursementPolicy.new(Disbursement, user:).apply(:view_all_balances?) }],
    "DisbursementPolicy#skip_balance_check?"           => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:skip_balance_check?) }],
    "DisbursementPolicy#skip_balance_check? (class)"   => [->(_event) { admin_signed_in? }, ->(_event, user) { DisbursementPolicy.new(Disbursement, user:).apply(:skip_balance_check?) }],
    "DisbursementPolicy#set_admin_options?"            => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:set_admin_options?) }],
    "DisbursementPolicy#set_scheduled_date?"           => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:set_scheduled_date?) }],
    "DisbursementPolicy#leave_payment_category_blank?" => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:leave_payment_category_blank?) }],
    "DisbursementPolicy#view_admin_step?"              => [->(_event) { auditor_signed_in? || admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:view_admin_step?) }],
    "DisbursementPolicy#return_to_admin_list?"         => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:return_to_admin_list?) }],
    "DisbursementPolicy#process_transfer?"             => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: create(:event), event:), user:).apply(:process_transfer?) }],
    "DisbursementPolicy#transfer_confirmation_letter?" => [->(event) { organizer_signed_in?(event) }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: create(:event), event:), user:).apply(:transfer_confirmation_letter?) }],
    "DisbursementPolicy#permitted_attributes"          => [
      # DisbursementsController#disbursement_params before it asked the policy.
      lambda do |_event|
        [:source_event_id, :event_id, :amount, :name, :scheduled_on, :transfer_type, :payment_category_slug, { repaid_ledger_item_ids: [] }, { file: [] }] +
          (admin_signed_in? ? [:should_charge_fee, :source_transaction_category_slug, :destination_transaction_category_slug] : [])
      end,
      ->(_event, user) { DisbursementPolicy.new(Disbursement, user:).permitted_attributes },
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
