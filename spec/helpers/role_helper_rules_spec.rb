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

  # Outbound transfers: ACH, wires, checks, PayPal and Wise.
  {
    "AchTransferPolicy#view_recipient_details?"   => [->(event) { organizer_signed_in?(event) }, ->(event, user) { AchTransferPolicy.new(AchTransfer.new(event:), user:).apply(:view_recipient_details?) }],
    "AchTransferPolicy#view_processing_tools?"    => [->(_event) { auditor_signed_in? }, ->(event, user) { AchTransferPolicy.new(AchTransfer.new(event:), user:).apply(:view_processing_tools?) }],
    "IncreaseCheckPolicy#view_processing_tools?"  => [->(_event) { auditor_signed_in? }, ->(event, user) { IncreaseCheckPolicy.new(IncreaseCheck.new(event:), user:).apply(:view_processing_tools?) }],
    "WirePolicy#view_processing_tools?"           => [->(_event) { auditor_signed_in? }, ->(event, user) { WirePolicy.new(Wire.new(event:), user:).apply(:view_processing_tools?) }],
    "WirePolicy#look_up_swift_tracking?"          => [->(_event) { auditor_signed_in? }, ->(event, user) { WirePolicy.new(Wire.new(event:), user:).apply(:look_up_swift_tracking?) }],
    "WirePolicy#view_tracking_link?"              => [->(event) { organizer_signed_in?(event) }, ->(event, user) { WirePolicy.new(Wire.new(event:), user:).apply(:view_tracking_link?) }],
    "WirePolicy#view_minimum_bypass_note?"        => [->(_event) { admin_signed_in? }, ->(_event, user) { WirePolicy.new(Wire, user:).apply(:view_minimum_bypass_note?) }],
    "PaypalTransferPolicy#view_processing_tools?" => [->(_event) { auditor_signed_in? }, ->(event, user) { PaypalTransferPolicy.new(PaypalTransfer.new(event:), user:).apply(:view_processing_tools?) }],
    "WiseTransferPolicy#view_processing_tools?"   => [->(_event) { auditor_signed_in? }, ->(event, user) { WiseTransferPolicy.new(WiseTransfer.new(event:), user:).apply(:view_processing_tools?) }],
    "EventPolicy#choose_saved_recipients?"        => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:choose_saved_recipients?) }],
    "EventPolicy#search_recipient_emails?"        => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:search_recipient_emails?) }],
    "AchTransferPolicy#permitted_attributes"      => [
      # AchTransfersController#ach_transfer_params before it asked the policy.
      ->(_event) { [:routing_number, :account_number, :recipient_email, :bank_name, :recipient_name, :amount_money, :payment_for, :send_email_notification, { file: [] }, :payment_recipient_id, :invoiced_at] + (admin_signed_in? ? [:scheduled_on] : []) },
      ->(_event, user) { AchTransferPolicy.new(AchTransfer, user:).permitted_attributes },
    ],
    "WiseTransferPolicy#permitted_attributes"     => [
      # WiseTransfersController#wise_transfer_params before it asked the policy.
      # It asked current_user.admin?; signed-out visitors never get there.
      lambda do |_event|
        [:memo, :amount, :payment_for, :recipient_name, :recipient_email, :account_number, :institution_number, :branch_number,
         :recipient_country, :currency, :address_line1, :address_line2, :address_city, :address_postal_code, :address_state,
         :wise_id, :wise_recipient_id, { file: [] }] + WiseTransfer.recipient_information_accessors + (current_user&.admin? ? [:usd_amount] : [])
      end,
      ->(_event, user) { WiseTransferPolicy.new(WiseTransfer, user:).permitted_attributes },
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
