# frozen_string_literal: true

require "rails_helper"

# What the role helpers and OrganizerPosition.role_at_least? answered before
# they were deleted, kept as the answers the rules that replaced them give.
module DeletedRoleHelpers
  def auditor_signed_in? = signed_in? && current_user&.auditor?
  def admin_signed_in? = signed_in? && current_user&.admin?
  def superadmin_signed_in? = signed_in? && current_user&.superadmin? && !current_session&.impersonated?

  # Auditors pass as readers, and admins up to member but not manager.
  def organizer_signed_in?(event = @event, as: :reader)
    return true if auditor_signed_in? && as == :reader
    return true if admin_signed_in? && as == :member
    return false unless signed_in? && event.present?

    required = OrganizerPosition.roles.fetch(as.to_s)
    event.ancestor_organizer_positions.any? do |position|
      next false unless position.user_id == current_user.id
      next position.manager? if as.to_s == "member" && position.event_id != event.id

      OrganizerPosition.roles.fetch(position.role) >= required
    end
  end

  # Admins pass every role.
  def role_at_least?(user, event, role)
    return false unless user.present? && event.present? && role.present?
    return true if user.admin?

    Authz::Membership.role_at_least?(user, event, role)
  end
end

# The rules that replace role helpers in views must answer what the helper
# answered, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers
  extend AuthorizationMatrix::DSL
  include DeletedRoleHelpers

  before { helper.extend(DeletedRoleHelpers) }

  # Records on the org each row is asked about. A transaction's orgs come from
  # its mappings, so the code here is given its one org directly.
  hcb_code = ->(event) { HcbCode.new.tap { it.instance_variable_set(:@events, [event]) } }
  ledger_item = ->(ledger) { Ledger::Item.new.tap { it.association(:primary_ledger).target = ledger } }
  with_event = ->(record, event) { record.tap { it.association(:event).target = event } }

  # The invoice rows create a sponsor, which otherwise calls Stripe.
  before { allow_any_instance_of(Sponsor).to receive(:create_stripe_customer) }

  {
    "auditor_or_reader?"                                               => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor_or_reader?) }],
    "admin_or_member?"                                                 => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_member?) }],
    "admin_or_manager?"                                                => [->(event) { role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_manager?) }],
    "auditor?"                                                         => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor?) }],
    "admin?"                                                           => [->(_event) { admin_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin?) }],
    "EventPolicy#view_as_team?"                                        => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_as_team?) }],
    "EventPolicy#link_to_team_pages?"                                  => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_to_team_pages?) }],
    "EventPolicy#subscribe_to_updates?"                                => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:subscribe_to_updates?) }],
    "EventPolicy#sort_tables?"                                         => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:sort_tables?) }],
    "EventPolicy#filter_by_tag?"                                       => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:filter_by_tag?) }],
    "EventPolicy#link_from_breadcrumb?"                                => [->(event) { organizer_signed_in?(event, as: :reader) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_from_breadcrumb?) }],
    "EventPolicy#view_quick_actions?"                                  => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_quick_actions?) }],
    "StaffPolicy#view_admin_dock_items?"                               => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_dock_items?) }],
    "StaffPolicy#view_admin_tools?"                                    => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_tools?) }],
    "StaffPolicy#view_admin_tools_while_pretending?"                   => [->(_event) { signed_in? && current_user.admin_override_pretend? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_tools_while_pretending?) }],
    "EventPolicy#view_admin_settings?"                                 => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_admin_settings?) }],
    "EventPolicy#filter_active_teenagers?"                             => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:filter_active_teenagers?) }],
    "EventPolicy#view_two_factor_authentication_statuses?"             => [->(event) { organizer_signed_in?(event, as: :manager) || auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_two_factor_authentication_statuses?) }],
    "EventPolicy#view_running_balances?"                               => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_running_balances?) }],
    "EventPolicy#order_transactions?"                                  => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:order_transactions?) }],
    "EventPolicy#view_transactions_list_as_page?"                      => [->(_event) { auditor_signed_in? }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_transactions_list_as_page?) }],
    "EventPolicy#list_every_organization?"                             => [->(_event) { auditor_signed_in? }, ->(_event, user) { EventPolicy.new(Event, user:).apply(:list_every_organization?) }],
    "EventPolicy#view_money_printer_names?"                            => [->(_event) { auditor_signed_in? }, ->(_event, user) { EventPolicy.new(Event, user:).apply(:view_money_printer_names?) }],
    "LedgerPolicy#run_raw_query?"                                      => [->(_event) { auditor_signed_in? }, ->(event, user) { LedgerPolicy.new(event.ledger, user:).apply(:run_raw_query?) }],
    "ReceiptPolicy#attach_csv?"                                        => [->(_event) { auditor_signed_in? }, ->(_event, user) { ReceiptPolicy.new(Receipt, user:).apply(:attach_csv?) }],
    "UserPolicy#view_admin_menu?"                                      => [->(_event) { auditor_signed_in? }, ->(_event, user) { UserPolicy.new(FactoryBot.create(:user), user:).apply(:view_admin_menu?) }],
    "UserPolicy#view_anyones_wrapped?"                                 => [->(_event) { auditor_signed_in? }, ->(_event, user) { UserPolicy.new(User, user:).apply(:view_anyones_wrapped?) }],
    "SponsorPolicy#choose_organization?"                               => [->(_event) { auditor_signed_in? }, ->(_event, user) { SponsorPolicy.new(Sponsor, user:).apply(:choose_organization?) }],
    "StaffPolicy#view_admin_sidebar?"                                  => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_sidebar?) }],
    "StaffPolicy#view_admin_pins?"                                     => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_admin_pins?) }],
    "StaffPolicy#view_home_admin_tools?"                               => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_home_admin_tools?) }],
    "StaffPolicy#use_admin_commands?"                                  => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:use_admin_commands?) }],
    "StaffPolicy#view_everyones_activity?"                             => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_everyones_activity?) }],
    "StaffPolicy#view_record_ids?"                                     => [->(_event) { admin_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_record_ids?) }],
    "StaffPolicy#open_admin_pages?"                                    => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:open_admin_pages?) }],
    "StaffPolicy#look_up_organizations_by_id?"                         => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:look_up_organizations_by_id?) }],
    "StaffPolicy#use_mini_profiler?"                                   => [->(_event) { current_user&.auditor? || false }, ->(_event, user) { Authz.for(user).allowed_to?(:use_mini_profiler?, :staff) }],
    "StaffPolicy#search_everything?"                                   => [->(_event) { current_user&.auditor? || false }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:search_everything?) }],
    "StaffPolicy#open_admin_engines?"                                  => [->(_event) { current_user&.admin? || false }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:open_admin_engines?) }],
    "StaffPolicy#open_auditor_engines?"                                => [->(_event) { current_user&.auditor? || false }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:open_auditor_engines?) }],
    "StaffPolicy#manage_oauth_applications?"                           => [->(_event) { current_user&.admin? || false }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:manage_oauth_applications?) }],
    "StripeCardPolicy#buy_from_blocked_merchants?"                     => [->(_event) { current_user&.admin? || false }, ->(event, user) { StripeCardPolicy.new(StripeCard.new(event:), user:).apply(:buy_from_blocked_merchants?) }],
    "StaffPolicy#view_page_load_stats?"                                => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:view_page_load_stats?) }],
    "StaffPolicy#audit_console_sessions?"                              => [->(_event) { auditor_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:audit_console_sessions?) }],
    "StaffPolicy#open_admin_popovers?"                                 => [->(_event) { admin_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:open_admin_popovers?) }],
    "StripeCard::PersonalizationDesignPolicy#choose_unlisted_designs?" => [->(_event) { auditor_signed_in? }, ->(_event, user) { StripeCard::PersonalizationDesignPolicy.new(StripeCard::PersonalizationDesign, user:).apply(:choose_unlisted_designs?) }],
    "EmburseCardRequestPolicy#show?"                                   => [->(_event) { auditor_signed_in? }, ->(event, user) { EmburseCardRequestPolicy.new(EmburseCardRequest.new(event:), user:).apply(:show?) }],
  }.merge(
    %i[view_org_nav? link_transactions? view_unpin_button? view_announcement_drafts? view_followers? view_get_started_guides?
       view_scoped_tags? view_private_sub_organizations? view_two_factor_authentication_activities?].to_h do |rule_name|
      ["EventPolicy##{rule_name}", [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(rule_name) }]]
    end,
    "EventPolicy#manage_reimbursements?"              => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:manage_reimbursements?) }],
    "Payroll::PositionPolicy#view_contract_document?" => [->(_event) { auditor_signed_in? }, ->(event, user) { Payroll::PositionPolicy.new(Payroll::Position.new(event:), user:).apply(:view_contract_document?) }],
  ).merge(
    {
      view_publish_button?: :publish?,
      view_edit_button?: :edit?,
      view_destroy_button?: :destroy?,
    }.to_h do |rule_name, button_rule|
      [
        "AnnouncementPolicy##{rule_name}",
        [
          ->(event) { AnnouncementPolicy.new(Announcement.new(event:, author: current_user), user: current_user).apply(button_rule) || auditor_signed_in? },
          ->(event, user) { AnnouncementPolicy.new(Announcement.new(event:, author: user), user:).apply(rule_name) },
        ]
      ]
    end
  ).merge(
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
    # A card's last four digits and a grant's fraud check are org data, so
    # auditors see them now too.
    "StripeCardPolicy#view_card_number?"                                => [
      ->(event) { role_at_least?(current_user, event, :reader) || auditor_signed_in? },
      ->(event, user) { StripeCardPolicy.new(StripeCard.new(event:), user:).apply(:view_card_number?) }
    ],
    "CardGrant::PreAuthorizationPolicy#view_pre_authorization_details?" => [
      ->(event) { role_at_least?(current_user, event, :reader) || auditor_signed_in? },
      ->(event, user) { CardGrant::PreAuthorizationPolicy.new(with_event.call(CardGrant::PreAuthorization.new, event), user:).apply(:view_pre_authorization_details?) }
    ],
    "CardGrantPolicy#view_settings_button?"                             => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { CardGrantPolicy.new(CardGrant.new(event:), user:).apply(:view_settings_button?) }],
    "EventPolicy#view_send_grant_button?"                               => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_send_grant_button?) }],
    "TransactionPolicy#use_rename_button?"                              => [->(event) { organizer_signed_in?(event) }, ->(event, user) { TransactionPolicy.new(with_event.call(Transaction.new, event), user:).apply(:use_rename_button?) }],
  ).merge(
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
    "RecurringDonationPolicy#cancel_for_donor?"   => [->(event) { role_at_least?(current_user, event, :manager) }, ->(event, user) { RecurringDonationPolicy.new(RecurringDonation.new(event:), user:).apply(:cancel_for_donor?) }],
  ).merge(
    "EventPolicy#view_verification_deposits?"                => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:view_verification_deposits?) }],
    "EventPolicy#export_transaction_details?"                => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:export_transaction_details?) }],
    "CanonicalTransactionPolicy#view_verification_deposits?" => [
      ->(event) { organizer_signed_in?(event) },
      ->(event, user) { CanonicalTransactionPolicy.new(CanonicalTransaction.new.tap { it.association(:event).target = event }, user:).apply(:view_verification_deposits?) }
    ],
    "CanonicalTransactionPolicy#rename_memo?"                => [
      ->(event) { role_at_least?(current_user, event, :member) },
      ->(event, user) { CanonicalTransactionPolicy.new(CanonicalTransaction.new.tap { it.association(:event).target = event }, user:).apply(:rename_memo?) }
    ],
    "CanonicalPendingTransactionPolicy#rename_memo?"         => [
      ->(event) { role_at_least?(current_user, event, :member) },
      ->(event, user) { CanonicalPendingTransactionPolicy.new(CanonicalPendingTransaction.new.tap { it.association(:event).target = event }, user:).apply(:rename_memo?) }
    ],
    "Ledger::ItemPolicy#view_verification_deposits?"         => [
      ->(event) { organizer_signed_in?(event) },
      ->(event, user) { Ledger::ItemPolicy.new(Ledger::Item.new.tap { it.association(:primary_ledger).target = Ledger.new(event:, primary: true) }, user:).apply(:view_verification_deposits?) }
    ],
    # A card grant's ledger has no org; the grant's pages set @event to the grant's org.
    "Ledger::ItemPolicy#view_verification_deposits? (grant)" => [
      ->(event) { organizer_signed_in?(event) },
      ->(event, user) { Ledger::ItemPolicy.new(Ledger::Item.new.tap { it.association(:primary_ledger).target = Ledger.new(card_grant: CardGrant.new(event:), primary: true) }, user:).apply(:view_verification_deposits?) }
    ],
    "Ledger::ItemPolicy#view_admin_only_comments?"           => [
      ->(_event) { auditor_signed_in? },
      ->(event, user) { Ledger::ItemPolicy.new(Ledger::Item.new.tap { it.association(:primary_ledger).target = Ledger.new(event:, primary: true) }, user:).apply(:view_admin_only_comments?) }
    ],
    "HcbCodePolicy#view_admin_only_comments?"                => [->(_event) { auditor_signed_in? }, ->(_event, user) { HcbCodePolicy.new(HcbCode.new, user:).apply(:view_admin_only_comments?) }],
    "EmburseTransactionPolicy#view_receipts?"                => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EmburseTransactionPolicy.new(EmburseTransaction.new(event:), user:).apply(:view_receipts?) }],
  ).merge(
    # Models and services that asked OrganizerPosition.role_at_least? about a
    # transfer's requester, an invoice's creator, a sub-organization's creator
    # and a repayment's linker.
    "DisbursementPolicy#front?"                                       => [->(event) { role_at_least?(current_user, event, :manager) }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(destination_event: event), user:).apply(:front?) }],
    "DisbursementPolicy#request_as_receiving_team?"                   => [->(event) { role_at_least?(current_user, event, :reader) }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(destination_event: event), user:).apply(:request_as_receiving_team?) }],
    "InvoicePolicy#send_without_notifying_managers?"                  => [->(event) { role_at_least?(current_user, event, :manager) }, ->(event, user) { InvoicePolicy.new(Invoice.new(sponsor: FactoryBot.create(:sponsor, event:)), user:).apply(:send_without_notifying_managers?) }],
    "EventPolicy#create_sub_organization_without_notifying_managers?" => [->(event) { role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:create_sub_organization_without_notifying_managers?) }],
    "EventPolicy#link_money_in_as_repayment?"                         => [->(event) { role_at_least?(current_user, event, :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:link_money_in_as_repayment?) }],
  ).each do |rule, (helper_answer, rule_answer)|
    describe rule do
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
          event, user = authz_world
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          expect(rule_answer.call(event, user)).to eq(helper.instance_exec(event, &helper_answer))
        end
      end
    end
  end

  # Card checks that also let the cardholder in. Each persona asks about a card
  # or grant someone else holds; "cardholder" holds it and has no other role.
  describe "card rules" do
    grant = ->(event, holder) { CardGrant.new(event:, user: holder) }
    card = lambda do |event, holder|
      StripeCard.new(event:, stripe_cardholder: StripeCardholder.new(user: holder)).tap { it.association(:user).target = holder }
    end
    emburse_card = ->(event, holder) { EmburseCard.new(event:, user: holder) }
    org = ->(event, _holder) { event }
    pre_authorization = lambda do |event, holder|
      CardGrant::PreAuthorization.new.tap do
        it.association(:event).target = event
        it.association(:user).target = holder
      end
    end

    {
      "EventPolicy#view_card_number?"                        => [org, ->(record) { organizer_signed_in?(record) }],
      "EventPolicy#open_card_page?"                          => [org, ->(record) { organizer_signed_in?(record) }],
      "EventPolicy#view_card_ordering?"                      => [org, ->(record) { organizer_signed_in?(record) }],
      "EventPolicy#view_your_cards_link?"                    => [org, ->(record) { organizer_signed_in?(record) }],
      "CardGrantPolicy#show?"                                => [grant, ->(record) { organizer_signed_in?(record.event) || record.user == current_user }],
      "CardGrantPolicy#contact_support?"                     => [grant, ->(record) { record.user == current_user || organizer_signed_in?(record.event, as: :member) }],
      "CardGrantPolicy#view_as_team?"                        => [grant, ->(record) { organizer_signed_in?(record.event) }],
      "CardGrantPolicy#view_pre_authorization_details?"      => [grant, ->(record) { organizer_signed_in?(record.event) }],
      "CardGrantPolicy#view_grant_details?"                  => [grant, ->(record) { organizer_signed_in?(record.event) }],
      "CardGrantPolicy#use_grant_controls?"                  => [grant, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      "StripeCardPolicy#transactions?"                       => [card, ->(record) { organizer_signed_in?(record.event) || record.user == current_user }],
      "StripeCardPolicy#view_charge_details?"                => [card, ->(record) { record.user == current_user || organizer_signed_in?(record.event) }],
      "StripeCardPolicy#view_verification_data?"             => [card, ->(record) { organizer_signed_in?(record.event) }],
      "StripeCardPolicy#view_cardholder_address?"            => [card, ->(record) { record.user == current_user || auditor_signed_in? }],
      "StripeCardPolicy#open_grant_card_page?"               => [card, ->(_record) { auditor_signed_in? }],
      "StripeCardPolicy#enable_cash_withdrawal?"             => [card, ->(_record) { admin_signed_in? }],
      "EmburseCardPolicy#view_on_emburse?"                   => [emburse_card, ->(record) { record.user == current_user || auditor_signed_in? }],
      "CardGrant::PreAuthorizationPolicy#organizer_approve?" => [pre_authorization, ->(record) { role_at_least?(current_user, record.event, :manager) }],
    }.each do |rule, (build_record, helper_answer)|
      describe rule do
        policy_class, rule_name = rule.split("#")

        (AuthorizationMatrix::PERSONAS + %i[cardholder]).each do |persona|
          # The cardholder is a signed-out persona's org with a new user signed in.
          it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona == :cardholder ? :signed_out : persona) do
            event, user = authz_world
            user = create(:user) if persona == :cardholder
            holder = persona == :cardholder ? user : create(:user)
            record = build_record.call(event, holder)
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

            expect(policy_class.constantize.new(record, user:).apply(rule_name.to_sym)).to eq(helper.instance_exec(record, &helper_answer))
          end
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
    "LegalEntityPolicy#relink_managed_legal_entities?"       => [->(_event) { admin_signed_in? }, ->(_event, user) { LegalEntityPolicy.new(LegalEntity, user:).apply(:relink_managed_legal_entities?) }],
    "Tax::FormPolicy#import_from_tax1099?"                   => [->(_event) { admin_signed_in? }, ->(_event, user) { Tax::FormPolicy.new(Tax::Form, user:).apply(:import_from_tax1099?) }],
    "CanonicalPendingTransactionPolicy#permitted_attributes" => [
      # CanonicalPendingTransactionsController#canonical_pending_transaction_params before it asked the policy.
      ->(_event) { admin_signed_in? ? [:fronted, :fee_waived] : [] },
      ->(_event, user) { CanonicalPendingTransactionPolicy.new(CanonicalPendingTransaction.new, user:).permitted_attributes },
    ],
  }.each do |rule, (helper_answer, rule_answer)|
    describe rule do
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
          event, user = authz_world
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
      it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
        _event, user = authz_world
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
          it "answers like the helper for #{persona.to_s.tr("_", " ")}#{", impersonated by an admin" if impersonated}",
             **(authz_world_metadata(persona) if AuthorizationMatrix::PERSONAS.include?(persona)) do
            user = authz_session_persona_user(persona)
            user_session = user && create(:user_session, user:, impersonated_by: (create(:user, :make_admin) if impersonated))
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user, current_session: user_session)

            expect(instance_exec(user, user_session, &rule_answer)).to eq(helper.instance_exec(&helper_answer))
          end
        end
      end
    end
  end

  # EventsController#promotions asked OrganizerPosition.role_at_least? for these.
  {
    "EventPolicy#claim_manager_perks?" => [:claim_manager_perks?, :manager],
    "EventPolicy#claim_member_perks?"  => [:claim_member_perks?, :member],
  }.each do |rule, (rule_name, role)|
    describe rule do
      {
        "an org with promotions"    => -> { authz_org },
        "a demo org"                => -> { authz_org(:demo_mode) },
        "a plan without promotions" => -> { authz_org(plan_type: Event::Plan::HackClubAffiliate) },
      }.each do |org_name, build_org|
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "answers like before for #{persona.to_s.tr("_", " ")} on #{org_name}", **authz_world_metadata(persona, build_org) do
            event, user = authz_world
            old_answer = role_at_least?(user, event, role) && !event.demo_mode? && event.plan.promotions_enabled?

            expect(EventPolicy.new(event, user:).apply(rule_name)).to eq(old_answer)
          end
        end
      end
    end
  end

  it "has an org with promotions where managers get perks" do
    event = authz_org
    expect(EventPolicy.new(event, user: authz_user(:manager, event)).apply(:claim_manager_perks?)).to be(true)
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
    "OrganizerPositionDeletionRequestPolicy#show?"       => [->(_event) { auditor_signed_in? }, ->(_event, user) { OrganizerPositionDeletionRequestPolicy.new(OrganizerPositionDeletionRequest.new, user:).apply(:show?) }],
    "OrganizerPositionInvitePolicy#permitted_attributes" => [
      # OrganizerPositionInvitesController#invite_params before it asked the policy.
      ->(_event) { [:email, :role, :enable_controls, :initial_control_allowance_amount] + (admin_signed_in? ? [:cosigner_email, :include_videos, :is_signee] : []) },
      ->(_event, user) { OrganizerPositionInvitePolicy.new(OrganizerPositionInvite, user:).permitted_attributes },
    ],
  }.each do |rule, (helper_answer, rule_answer)|
    describe rule do
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
          event, user = authz_world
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
        it "answers like before for #{persona.to_s.tr("_", " ")} with #{case_name}", **authz_world_metadata(persona) do
          event, user = authz_world
          account = create(:g_suite_account, g_suite: create(:g_suite, event:))
          account.update_column(:backup_email, backup_email.call(user))
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          old_answer = helper.auditor_signed_in? || account.backup_email == helper.current_user&.email
          expect(GSuiteAccountPolicy.new(account, user:).apply(:view_backup_email?)).to eq(old_answer)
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
        it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
          event, user = authz_world
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          expect(instance_exec(event, user, &rule_answer)).to eq(helper.instance_exec(event, &helper_answer))
        end
      end
    end
  end

  # Reimbursement checks. Each persona asks about a report or expense someone
  # else filed; the views keep their checks on the report's state and creator.
  describe "reimbursement rules" do
    org = ->(event) { event }
    report = ->(event, state = "draft") { Reimbursement::Report.new(event:, user: FactoryBot.create(:user), aasm_state: state) }
    orgless_report = ->(_event) { report.call(nil) }
    submitted_report = ->(event) { report.call(event, "submitted") }
    requested_report = ->(event) { report.call(event, "reimbursement_requested") }
    expense = ->(event) { Reimbursement::Expense.new(report: FactoryBot.create(:reimbursement_report, event:)) }
    orgless_expense = ->(_event) { expense.call(nil) }

    [
      [EventPolicy, :skip_reimbursee_prefill?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :record_as_inviter?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :return_to_org_reimbursements?, org, ->(record) { admin_signed_in? || organizer_signed_in?(record) }],
      [EventPolicy, :view_org_nav_on_own_reports?, org, ->(_record) { auditor_signed_in? }],
      [Reimbursement::ReportPolicy, :review_report?, report, ->(record) { role_at_least?(current_user, record.event, :manager) || admin_signed_in? }],
      [Reimbursement::ReportPolicy, :review_report?, orgless_report, ->(record) { role_at_least?(current_user, record.event, :manager) || admin_signed_in? }, "with no org"],
      [Reimbursement::ReportPolicy, :skip_choosing_reviewer?, report, ->(record) { role_at_least?(current_user, record.event, :manager) }],
      [Reimbursement::ReportPolicy, :use_hcb_review_controls?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :move_to_any_org?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :move_expenses_to_any_org?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :change_own_maximum_amount?, report, ->(_record) { current_user&.admin? || false }],
      [Reimbursement::ReportPolicy, :view_destroy_button?, report, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      [Reimbursement::ReportPolicy, :view_destroy_button?, orgless_report, ->(record) { organizer_signed_in?(record.event, as: :member) }, "with no org"],
      [Reimbursement::ReportPolicy, :view_settings_button?, report, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      [Reimbursement::ReportPolicy, :view_settings_button?, orgless_report, ->(record) { organizer_signed_in?(record.event, as: :member) }, "with no org"],
      [Reimbursement::ReportPolicy, :payout_methods?, report, ->(_record) { admin_signed_in? }],
      [Reimbursement::ReportPolicy, :destroy?, submitted_report, ->(_record) { current_user&.admin? || false }, "on a submitted report"],
      [Reimbursement::ReportPolicy, :destroy?, requested_report, ->(_record) { current_user&.admin? || false }, "on a report sent to HCB for review"],
      [Reimbursement::ExpensePolicy, :review_expense?, expense, ->(record) { role_at_least?(current_user, record.report.event, :manager) || admin_signed_in? }],
      [Reimbursement::ExpensePolicy, :review_expense?, orgless_expense, ->(record) { role_at_least?(current_user, record.report.event, :manager) || admin_signed_in? }, "with no org"],
      [Reimbursement::ExpensePolicy, :admin_move?, expense, ->(_record) { admin_signed_in? }],
    ].each do |policy_class, rule, build_record, helper_answer, context|
      describe [policy_class.name, "##{rule}", (" #{context}" if context)].join do
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
            event, user = authz_world
            record = build_record.call(event)
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

            expect(policy_class.new(record, user:).apply(rule)).to eq(helper.instance_exec(record, &helper_answer))
          end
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
    "DisbursementPolicy#view_admin_options?"           => [->(_event) { auditor_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:view_admin_options?) }],
    "DisbursementPolicy#return_to_admin_list?"         => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: event), user:).apply(:return_to_admin_list?) }],
    "DisbursementPolicy#process_transfer?"             => [->(_event) { admin_signed_in? }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: create(:event), event:), user:).apply(:process_transfer?) }],
    "DisbursementPolicy#transfer_confirmation_letter?" => [->(event) { organizer_signed_in?(event) }, ->(event, user) { DisbursementPolicy.new(Disbursement.new(source_event: create(:event), event:), user:).apply(:transfer_confirmation_letter?) }],
    "DisbursementPolicy#permitted_attributes"          => [
      # DisbursementsController#disbursement_params before it asked the policy.
      lambda do |_event|
        [:source_event_id, :event_id, :amount, :name, :scheduled_on, :transfer_type, :payment_category_slug, { repaid_ledger_item_ids: [] }, { repaid_amounts: {} }, { file: [] }] +
          (admin_signed_in? ? [:should_charge_fee, :source_transaction_category_slug, :destination_transaction_category_slug] : [])
      end,
      ->(_event, user) { DisbursementPolicy.new(Disbursement, user:).permitted_attributes },
    ],
  }.each do |rule, (helper_answer, rule_answer)|
    describe rule do
      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
          event, user = authz_world
          allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

          expect(instance_exec(event, user, &rule_answer)).to eq(helper.instance_exec(event, &helper_answer))
        end
      end
    end
  end

  # The rest of the org pages. Each persona asks about a record on the test
  # org; the views keep their other checks.
  describe "org page rules" do
    org = ->(event) { event }
    no_org = ->(_event) { nil }
    announcement = ->(event) { Announcement.new(event:) }
    g_suite = ->(event) { GSuite.new(event:) }
    g_suite_account = ->(event) { GSuiteAccount.new(g_suite: GSuite.new(event:)).tap { it.association(:event).target = event } }

    [
      # Auditors now see Hack Club HQ's totals, money flow and yearly insights,
      # like the rest of an org's data.
      [EventPolicy, :view_full_history?, org, ->(record) { role_at_least?(current_user, record, :reader) || auditor_signed_in? }],
      [EventPolicy, :view_create_announcement_button?, org, ->(record) { organizer_signed_in?(record, as: :member) }],
      [EventPolicy, :view_order_card_button?, org, ->(record) { organizer_signed_in?(record, as: :member) }],
      [EventPolicy, :view_send_invoice_button?, org, ->(record) { organizer_signed_in?(record, as: :member) }],
      [EventPolicy, :submit_invoice_form?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :reset_donation_goal?, org, ->(record) { organizer_signed_in?(record, as: :manager) }],
      [EventPolicy, :view_own_name_on_comments?, org, ->(record) { organizer_signed_in?(record) }],
      [EventPolicy, :view_own_name_on_comments?, no_org, ->(record) { organizer_signed_in?(record) }, "with no org"],
      [AnnouncementPolicy, :view_actions?, announcement, ->(record) { organizer_signed_in?(record.event, as: :member) }],
      [GSuitePolicy, :view_accounts?, g_suite, ->(record) { organizer_signed_in?(record.event) }],
      [GSuitePolicy, :view_verification_key?, g_suite, ->(record) { organizer_signed_in?(record.event) }],
      [GSuiteAccountPolicy, :view_reset_and_suspend_links?, g_suite_account, ->(record) { organizer_signed_in?(record.g_suite.event) }],
    ].each do |policy_class, rule, build_record, helper_answer, context|
      describe [policy_class.name, "##{rule}", (" #{context}" if context)].join do
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "answers like the helper for #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
            event, user = authz_world
            record = build_record.call(event)
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

            expect(policy_class.new(record, user:).apply(rule)).to eq(helper.instance_exec(record, &helper_answer))
          end
        end
      end
    end
  end

  def authz_session_persona_user(persona)
    case persona
    when :superadmin then create(:user, access_level: :superadmin)
    when :superadmin_pretending then create(:user, access_level: :superadmin, pretend_is_not_admin: true)
    else authz_world.last
    end
  end
end
