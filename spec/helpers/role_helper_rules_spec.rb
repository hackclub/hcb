# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  # Records on the org each row is asked about. A transaction's orgs come from
  # its mappings, so the code here is given its one org directly.
  hcb_code = ->(event) { HcbCode.new.tap { it.instance_variable_set(:@events, [event]) } }
  ledger_item = ->(ledger) { Ledger::Item.new.tap { it.association(:primary_ledger).target = ledger } }
  with_event = ->(record, event) { record.tap { it.association(:event).target = event } }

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
    # Ledger and card rows
    "EmburseCardPolicy#view_card_number?"                               => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EmburseCardPolicy.new(EmburseCard.new(event:), user:).apply(:view_card_number?) }],
    "EmburseCardPolicy#open_card_page?"                                 => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EmburseCardPolicy.new(EmburseCard.new(event:), user:).apply(:open_card_page?) }],
    "DonationPolicy#view_card_number?"                                  => [->(event) { organizer_signed_in?(event) }, ->(event, user) { DonationPolicy.new(Donation.new(event:), user:).apply(:view_card_number?) }],
    "InvoicePolicy#view_card_number?"                                   => [->(event) { organizer_signed_in?(event) }, ->(event, user) { InvoicePolicy.new(with_event.call(Invoice.new, event), user:).apply(:view_card_number?) }],
    "DonationPolicy#view_edit_donor_button?"                            => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { DonationPolicy.new(Donation.new(event:), user:).apply(:view_edit_donor_button?) }],
    "HcbCodePolicy#view_memo_details?"                                  => [->(event) { organizer_signed_in?(event) }, ->(event, user) { HcbCodePolicy.new(hcb_code.call(event), user:).apply(:view_memo_details?) }],
    "HcbCodePolicy#use_transaction_menu?"                               => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { HcbCodePolicy.new(hcb_code.call(event), user:).apply(:use_transaction_menu?) }],
    "HcbCodePolicy#edit?"                                               => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { HcbCodePolicy.new(hcb_code.call(event), user:).apply(:edit?) }],
    "Ledger::ItemPolicy#remove_tag?"                                    => [
      ->(event) { organizer_signed_in?(event, as: :member) },
      ->(event, user) { Ledger::ItemPolicy.new(ledger_item.call(Ledger.new(event:, primary: true)), user:).apply(:remove_tag?) }
    ],
    # A card grant's ledger has no org; the grant's pages set @event to the grant's org.
    "Ledger::ItemPolicy#remove_tag? (grant)"                            => [
      ->(event) { organizer_signed_in?(event, as: :member) },
      ->(event, user) { Ledger::ItemPolicy.new(ledger_item.call(Ledger.new(card_grant: CardGrant.new(event:), primary: true)), user:).apply(:remove_tag?) }
    ],
    "StripeCardPolicy#view_merchant_details?"                           => [->(event) { organizer_signed_in?(event) }, ->(event, user) { StripeCardPolicy.new(StripeCard.new(event:), user:).apply(:view_merchant_details?) }],
    "StripeCardPolicy#view_verification_data?"                          => [->(event) { organizer_signed_in?(event) }, ->(event, user) { StripeCardPolicy.new(StripeCard.new(event:), user:).apply(:view_verification_data?) }],
    # A card's last four digits and a grant's fraud check are org data, so
    # auditors see them now too.
    "StripeCardPolicy#view_card_number?"                                => [
      ->(event) { OrganizerPosition.role_at_least?(current_user, event, :reader) || auditor_signed_in? },
      ->(event, user) { StripeCardPolicy.new(StripeCard.new(event:), user:).apply(:view_card_number?) }
    ],
    "CardGrant::PreAuthorizationPolicy#view_pre_authorization_details?" => [
      ->(event) { OrganizerPosition.role_at_least?(current_user, event, :reader) || auditor_signed_in? },
      ->(event, user) { CardGrant::PreAuthorizationPolicy.new(with_event.call(CardGrant::PreAuthorization.new, event), user:).apply(:view_pre_authorization_details?) }
    ],
    "CardGrantPolicy#view_settings_button?"                             => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { CardGrantPolicy.new(CardGrant.new(event:), user:).apply(:view_settings_button?) }],
    "EventPolicy#view_send_grant_button?"                               => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_send_grant_button?) }],
    "TransactionPolicy#use_rename_button?"                              => [->(event) { organizer_signed_in?(event) }, ->(event, user) { TransactionPolicy.new(with_event.call(Transaction.new, event), user:).apply(:use_rename_button?) }],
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
