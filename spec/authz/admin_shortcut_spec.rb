# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::AdminShortcut do
  let(:event) { create(:event) }
  let(:admin) { create(:user, :make_admin) }
  let(:roles) { Authz::Membership::ROLES }
  let(:reports) { [] }

  # Each example starts and ends with an empty Current, as a request does.
  before do
    Current.reset
    allow(Appsignal).to receive(:report_error) { |error, &block| reports << [error, block] }
  end

  after { Current.reset }

  def reported_sites
    expect(reports.map(&:first)).to all(be_a(described_class::Difference))
    reports.map { it.first.message }
  end

  def policy_class(&block)
    Class.new(ApplicationPolicy) do
      def self.name = "TestPolicy"
      def membership_event = record
      class_eval(&block)
    end
  end

  context "with the flag off" do
    it "keeps every role for admins, in OrganizerPosition and policies alike" do
      policy = policy_class { %i[reader member manager].each { |role| define_method(:"#{role}_role?") { send(:"#{role}?") } } }.new(event, user: admin)

      expect(roles.map { OrganizerPosition.role_at_least?(admin, event, it) }).to all(be(true))
      expect(%i[reader_role? member_role? manager_role?].map { policy.apply(it) }).to all(be(true))
    end

    it "reports a role only the shortcut gave, once per call site, and answers as before" do
      line = __LINE__ + 1
      answers = Array.new(2) { OrganizerPosition.role_at_least?(admin, event, :manager) }
      site = "#{Pathname(__FILE__).relative_path_from(Rails.root)}:#{line}"

      expect(answers).to eq([true, true])
      expect(reported_sites).to eq(["#{site} answers true with the admin shortcut and false without"])
    end

    it "groups reports by call site under the authz namespace" do
      policy = policy_class { def show? = manager? }.new(event, user: admin)
      policy.apply(:show?)
      allow(Appsignal).to receive_messages(set_namespace: nil, set_action: nil, add_tags: nil)

      reports.sole.last.call

      expect(Appsignal).to have_received(:set_namespace).with("authz")
      expect(Appsignal).to have_received(:set_action).with("TestPolicy#show?")
      expect(Appsignal).to have_received(:add_tags).with(site: "TestPolicy#show?", old: true, new: false, user_id: admin.id, record: "Event##{event.id}")
    end

    it "reports nothing for an admin who holds the role anyway" do
      create(:organizer_position, event:, user: admin, role: :manager)

      expect(OrganizerPosition.role_at_least?(admin, event, :manager)).to be(true)
      expect(Appsignal).not_to have_received(:report_error)
    end

    it "doesn't ask the flag or report for anyone but admins" do
      allow(Flipper).to receive(:enabled?).and_call_original
      member = create(:organizer_position, event:, role: :member).user

      expect(roles.map { OrganizerPosition.role_at_least?(member, event, it) }).to eq([true, true, false])
      expect(roles.map { OrganizerPosition.role_at_least?(create(:user, :make_auditor), event, it) }).to all(be(false))
      expect(Flipper).not_to have_received(:enabled?).with(described_class::FLAG, anything)
      expect(Appsignal).not_to have_received(:report_error)
    end

    describe "in a policy rule" do
      it "reports the rule when its answer changes, and answers as before" do
        policy = policy_class { def show? = manager? }.new(event, user: admin)

        expect(policy.apply(:show?)).to be(true)
        expect(reported_sites).to eq(["TestPolicy#show? answers true with the admin shortcut and false without"])
      end

      it "reports nothing when the rule lets staff in anyway" do
        policy = policy_class { def show? = staff?(:read) || reader? }.new(event, user: admin)

        expect(policy.apply(:show?)).to be(true)
        expect(Appsignal).not_to have_received(:report_error)
      end

      it "compares only the rule it was asked, counting the rules and model methods it calls" do
        other = create(:event)
        stub_const("EventPolicy", Class.new(ApplicationPolicy) do
          def membership_event = record
          def show? = reader?
        end)
        policy = policy_class do
          define_method(:nested?) { allowed_to?(:show?, other) }
          def same_policy? = check?(:nested?)
          def model? = OrganizerPosition.role_at_least?(user, record, :manager)
        end.new(event, user: admin)

        expect(%i[nested? same_policy? model?].map { policy.apply(it) }).to all(be(true))
        expect(reported_sites).to eq([
                                       "TestPolicy#nested? answers true with the admin shortcut and false without",
                                       "TestPolicy#same_policy? answers true with the admin shortcut and false without",
                                       "TestPolicy#model? answers true with the admin shortcut and false without",
                                     ])
      end

      it "reports a rule that raises without the shortcut, and still answers" do
        policy = policy_class { def show? = manager? || raise(ArgumentError) }.new(event, user: admin)

        expect(policy.apply(:show?)).to be(true)
        expect(reported_sites).to eq(["TestPolicy#show? answers true with the admin shortcut and ArgumentError without"])
      end

      it "runs the rule once for everyone else" do
        calls = 0
        member = create(:organizer_position, event:, role: :manager).user
        policy = policy_class { define_method(:show?) { (calls += 1) && manager? } }

        expect(policy.new(event, user: member).apply(:show?)).to be(true)
        expect(policy.new(event, user: create(:user)).apply(:show?)).to be(false)
        expect(calls).to eq(2)
        expect(Appsignal).not_to have_received(:report_error)
      end
    end
  end

  context "with the flag on for an admin" do
    before { Flipper.enable(described_class::FLAG, admin) }

    it "gives them only the roles they hold, in OrganizerPosition and policies alike" do
      create(:organizer_position, event:, user: admin, role: :member)
      policy = policy_class { %i[reader member manager].each { |role| define_method(:"#{role}_role?") { send(:"#{role}?") } } }.new(event, user: admin)

      expect(roles.map { OrganizerPosition.role_at_least?(admin, event, it) }).to eq([true, true, false])
      expect(%i[reader_role? member_role? manager_role?].map { policy.apply(it) }).to eq([true, true, false])
      expect(Appsignal).not_to have_received(:report_error)
    end

    it "leaves staff? alone" do
      policy = policy_class { def show? = staff?(:write) || manager? }.new(event, user: admin)

      expect(policy.apply(:show?)).to be(true)
    end

    it "leaves other admins on the shortcut" do
      expect(OrganizerPosition.role_at_least?(create(:user, :make_admin), event, :manager)).to be(true)
      expect(OrganizerPosition.role_at_least?(admin, event, :manager)).to be(false)
    end

    it "applies to the v4 API's ApiAdminContext too" do
      context = ApiAdminContext.new(admin, create(:api_token, user: admin, scopes: "admin:write"))

      expect(OrganizerPosition.role_at_least?(context, event, :reader)).to be(false)
    end

    it "stops fronting an admin's transfer into an org they don't manage" do
      source = instance_double(Event, plan: instance_double(Event::Plan, front_disbursements_enabled?: true))

      expect(Disbursement.frontable?(source_event: source, destination_event: event, requested_by: admin)).to be(false)
      expect(Disbursement.frontable?(source_event: source, destination_event: event, requested_by: create(:user, :make_admin))).to be(true)
    end
  end
end
