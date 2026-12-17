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

  # EventsController#promotions asked OrganizerPosition.role_at_least? for these.
  {
    "EventPolicy#manager_perks?" => [:manager_perks?, :manager],
    "EventPolicy#member_perks?"  => [:member_perks?, :member],
  }.each do |rule, (rule_name, role)|
    describe rule do
      {
        "an org with promotions"    => -> { authz_org },
        "a demo org"                => -> { authz_org(:demo_mode) },
        "a plan without promotions" => -> { authz_org(plan_type: Event::Plan::HackClubAffiliate) },
      }.each do |org_name, build_org|
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "answers like before for #{persona.to_s.tr("_", " ")} on #{org_name}" do
            event = instance_exec(&build_org)
            user = authz_user(persona, event)
            old_answer = OrganizerPosition.role_at_least?(user, event, role) && !event.demo_mode? && event.plan.promotions_enabled?

            expect(EventPolicy.new(event, user:).apply(rule_name)).to eq(old_answer)
          end
        end
      end
    end
  end

  it "has an org with promotions where managers get perks" do
    event = authz_org
    expect(EventPolicy.new(event, user: authz_user(:manager, event)).apply(:manager_perks?)).to be(true)
  end
end
