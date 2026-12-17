# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  # The invoice rows create a sponsor, which otherwise calls Stripe.
  before { allow_any_instance_of(Sponsor).to receive(:create_stripe_customer) }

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
    # Donations and invoices
    "EventPolicy#view_donor_details?"             => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_donor_details?) }],
    "EventPolicy#skip_donor_prefill?"             => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:skip_donor_prefill?) }],
    "EventPolicy#edit?"                           => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:edit?) }],
    "DonationPolicy#view_donor_details?"          => [->(event) { organizer_signed_in?(event) }, ->(event, user) { DonationPolicy.new(Donation.new(event:), user:).apply(:view_donor_details?) }],
    "DonationPolicy#refund?"                      => [->(_event) { admin_signed_in? }, ->(event, user) { DonationPolicy.new(Donation.new(event:), user:).apply(:refund?) }],
    "InvoicePolicy#view_sponsor_details?"         => [->(event) { organizer_signed_in?(event) }, ->(event, user) { InvoicePolicy.new(Invoice.new(sponsor: FactoryBot.create(:sponsor, event:)), user:).apply(:view_sponsor_details?) }],
    "InvoicePolicy#hosted?"                       => [->(event) { organizer_signed_in?(event) }, ->(event, user) { InvoicePolicy.new(Invoice.new(sponsor: FactoryBot.create(:sponsor, event:)), user:).apply(:hosted?) }],
    "InvoicePolicy#refund?"                       => [->(_event) { admin_signed_in? }, ->(_event, user) { InvoicePolicy.new(Invoice.new, user:).apply(:refund?) }],
    "RecurringDonationPolicy#view_donor_popover?" => [->(_event) { current_user&.admin? || false }, ->(event, user) { RecurringDonationPolicy.new(RecurringDonation.new(event:), user:).apply(:view_donor_popover?) }],
    "RecurringDonationPolicy#cancel_for_donor?"   => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { RecurringDonationPolicy.new(RecurringDonation.new(event:), user:).apply(:cancel_for_donor?) }],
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
