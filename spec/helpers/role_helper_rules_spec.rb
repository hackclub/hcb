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
  }.merge(
    # Donations and invoices. Pages whose @event can be nil ask StaffPolicy#read? then.
    "StaffPolicy#read? with no org"        => [->(_event) { organizer_signed_in?(nil) }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:read?) }],
    "DonationPolicy#refund?"               => [->(_event) { admin_signed_in? }, ->(event, user) { DonationPolicy.new(Donation.new(event:), user:).apply(:refund?) }],
    "InvoicePolicy#refund?"                => [->(_event) { admin_signed_in? }, ->(_event, user) { InvoicePolicy.new(Invoice.new, user:).apply(:refund?) }],
    "RecurringDonationPolicy#admin_frame?" => [->(_event) { current_user&.admin? || false }, ->(event, user) { RecurringDonationPolicy.new(RecurringDonation.new(event:), user:).apply(:admin_frame?) }],
    "EventPolicy#update?"                  => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:update?) }],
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
end
