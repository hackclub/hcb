# frozen_string_literal: true

require "rails_helper"

# The rules that replace role helpers in views must answer what the helper
# answers today, for every kind of viewer.
RSpec.describe "Rules that replace role helpers", type: :helper do
  include AuthorizationMatrix::Helpers

  {
    "auditor_or_reader?"                                               => [->(event) { organizer_signed_in?(event) }, ->(event, user) { EventPolicy.new(event, user:).apply(:auditor_or_reader?) }],
    "admin_or_member?"                                                 => [->(event) { organizer_signed_in?(event, as: :member) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_member?) }],
    "admin_or_manager?"                                                => [->(event) { OrganizerPosition.role_at_least?(current_user, event, :manager) }, ->(event, user) { EventPolicy.new(event, user:).apply(:admin_or_manager?) }],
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
    "StaffPolicy#open_admin_popovers?"                                 => [->(_event) { admin_signed_in? }, ->(_event, user) { StaffPolicy.new(:staff, user:).apply(:open_admin_popovers?) }],
    "StripeCard::PersonalizationDesignPolicy#choose_unlisted_designs?" => [->(_event) { auditor_signed_in? }, ->(_event, user) { StripeCard::PersonalizationDesignPolicy.new(StripeCard::PersonalizationDesign, user:).apply(:choose_unlisted_designs?) }],
    "EmburseCardRequestPolicy#show?"                                   => [->(_event) { auditor_signed_in? }, ->(event, user) { EmburseCardRequestPolicy.new(EmburseCardRequest.new(event:), user:).apply(:show?) }],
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
      "CardGrant::PreAuthorizationPolicy#organizer_approve?" => [pre_authorization, ->(record) { OrganizerPosition.role_at_least?(current_user, record.event, :manager) }],
    }.each do |rule, (build_record, helper_answer)|
      describe rule do
        policy_class, rule_name = rule.split("#")

        (AuthorizationMatrix::PERSONAS + %i[cardholder]).each do |persona|
          it "answers like the helper for #{persona.to_s.tr("_", " ")}" do
            event = authz_org
            user = persona == :cardholder ? create(:user) : authz_user(persona, event)
            holder = persona == :cardholder ? user : create(:user)
            record = build_record.call(event, holder)
            allow(helper).to receive_messages(signed_in?: user.present?, current_user: user)

            expect(policy_class.constantize.new(record, user:).apply(rule_name.to_sym)).to eq(helper.instance_exec(record, &helper_answer))
          end
        end
      end
    end
  end
end
