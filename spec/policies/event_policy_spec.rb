# frozen_string_literal: true

require "rails_helper"

RSpec.describe EventPolicy, type: :policy do
  # Total revenue and total expenses, for the same people as view_income_and_expenses?.
  %i[view_income_and_expenses? view_totals?].each do |rule|
    describe "##{rule}" do
      on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
      hiding_plan = Event::Plan::HackClubAffiliate

      describe "on a private org" do
        rule_matrix rule, record: ->(event) { event }, web: on_the_org + %i[auditor admin], v4: on_the_org
      end

      describe "on a transparent org" do
        rule_matrix rule, record: ->(event) { event }, org: -> { authz_org(transparent: true) },
                          web: AuthorizationMatrix::PERSONAS, v4: AuthorizationMatrix::PERSONAS
      end

      describe "on a plan that hides income and expenses" do
        rule_matrix rule, record: ->(event) { event }, org: -> { authz_org(transparent: true, plan_type: hiding_plan) }, web: [], v4: []
      end

      describe "on a plan that hides income and expenses, with the flag on for the viewer" do
        rule_matrix rule, org: -> { authz_org(transparent: true, plan_type: hiding_plan) },
                          web: AuthorizationMatrix::PERSONAS - %i[signed_out], v4: AuthorizationMatrix::PERSONAS - %i[signed_out],
                          record: ->(event, user) { event.tap { Flipper.enable_actor(:view_hq_income_and_expenses, user) if user } }
      end
    end
  end

  describe "#sub_organizations?" do
    let_it_be(:event) { create(:event, is_public: true) }

    subject { described_class.new(event, user: nil).apply(:sub_organizations?) }

    context "when the only sub-organization is private" do
      before { create(:event, parent: event, is_public: false) }

      it { is_expected.to eq(false) }
    end

    context "when the only sub-organization is hidden" do
      before { create(:event, parent: event, is_public: true, hidden_at: Time.current) }

      it { is_expected.to eq(false) }
    end

    context "when a transparent sub-organization exists" do
      before { create(:event, parent: event, is_public: true) }

      it { is_expected.to eq(true) }
    end

    context "when the only sub-organization has been deleted" do
      before { create(:event, parent: event, is_public: true).destroy }

      it { is_expected.to eq(false) }
    end

    context "as an organizer of an organization whose roster is entirely private" do
      let_it_be(:organizer) { create(:user) }

      subject { described_class.new(event, user: organizer).apply(:sub_organizations?) }

      before_all do
        create(:organizer_position, user: organizer, event:)
      end

      before do
        create(:event, parent: event, is_public: false)
      end

      it { is_expected.to eq(true) }
    end
  end

  describe "#create_sub_organization?" do
    let_it_be(:event) { create(:event) }
    let(:user) { create(:user) }

    subject { described_class.new(event, user: user).apply(:create_sub_organization?) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    context "when sub-organizations are not enabled on the event" do
      before { create(:organizer_position, user:, event:, role: :manager) }

      it { is_expected.to eq(false) }
    end

    context "when sub-organizations are enabled" do
      before { event.config.update!(subevent_plan: Event::Plan::Standard.name) }

      context "as a manager" do
        before { create(:organizer_position, user:, event:, role: :manager) }

        it { is_expected.to eq(true) }
      end

      context "as a member" do
        before { create(:organizer_position, user:, event:, role: :member) }

        it "is denied by default" do
          is_expected.to eq(false)
        end

        it "is allowed when the member_subevent_creation flag is enabled for the event" do
          Flipper.enable(:member_subevent_creation, event)

          is_expected.to eq(true)
        end
      end

      context "as a reader" do
        before do
          create(:organizer_position, user:, event:, role: :reader)
          Flipper.enable(:member_subevent_creation, event)
        end

        it "is denied even when the flag is enabled" do
          is_expected.to eq(false)
        end
      end

      context "as an admin without a position" do
        let(:user) { create(:user, :make_admin) }

        it { is_expected.to eq(true) }
      end

      context "as a manager of an ancestor org creating on a subevent" do
        let_it_be(:subevent) { create(:event, parent: event) }

        subject { described_class.new(subevent, user: user).apply(:create_sub_organization?) }

        before do
          create(:organizer_position, user:, event:, role: :manager)
          subevent.config.update!(subevent_plan: Event::Plan::Standard.name)
        end

        it "is allowed without the flag" do
          is_expected.to eq(true)
        end
      end
    end
  end

  describe "#ledger?" do
    let_it_be(:event) { create(:event) }
    let(:user) { create(:user) }

    subject { described_class.new(event, user: user).apply(:ledger?) }

    context "as an auditor" do
      let(:user) { create(:user, :make_auditor) }

      it "is allowed" do
        is_expected.to eq(true)
      end
    end
  end

  describe "#edit?" do
    let_it_be(:event) { create(:event) }
    let(:user) { create(:user) }

    subject { described_class.new(event, user: user).apply(:edit?) }

    context "as a reader" do
      before { create(:organizer_position, user:, event:, role: :reader) }

      it "is allowed to view settings" do
        is_expected.to eq(true)
      end

      it "is not allowed to update settings" do
        expect(described_class.new(event, user: user).apply(:update?)).to eq(false)
      end
    end

    context "as a manager" do
      before { create(:organizer_position, user:, event:, role: :manager) }

      it { is_expected.to eq(true) }
    end

    context "as an auditor without a position" do
      let(:user) { create(:user, :make_auditor) }

      it { is_expected.to eq(true) }
    end

    context "without a position" do
      it { is_expected.to eq(false) }
    end
  end

  describe "#account_number?" do
    let_it_be(:event) { create(:event) }
    let(:user) { create(:user) }

    subject { described_class.new(event, user: user).apply(:account_number?) }

    before { allow(event.plan).to receive(:account_number_enabled?).and_return(true) }

    context "as a reader" do
      before { create(:organizer_position, user:, event:, role: :reader) }

      it { is_expected.to eq(false) }
    end

    context "as a member" do
      before { create(:organizer_position, user:, event:, role: :member) }

      it { is_expected.to eq(false) }
    end

    context "as a manager" do
      before { create(:organizer_position, user:, event:, role: :manager) }

      it { is_expected.to eq(true) }
    end

    context "as an auditor without a position" do
      let(:user) { create(:user, :make_auditor) }

      it { is_expected.to eq(true) }
    end

    context "when the plan does not enable account numbers" do
      before do
        create(:organizer_position, user:, event:, role: :manager)
        allow(event.plan).to receive(:account_number_enabled?).and_return(false)
      end

      it { is_expected.to eq(false) }
    end
  end

  describe "payments and contractors rollout" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }
    let(:payee) { create(:payee, event:) }

    it "keeps payments for an org that has already sent one" do
      payment = create(:payment, payee:)

      expect(described_class.new(event, user:).apply(:payments?)).to eq(true)
      expect(described_class.new(event, user:).apply(:create_payment?)).to eq(true)
      expect(PaymentPolicy.new(payment, user:).apply(:cancel?)).to eq(true)
    end

    it "keeps contractors for an org that has already hired one" do
      create(:payroll_position, payee:)

      expect(described_class.new(event, user:).apply(:contractors?)).to eq(true)
    end

    it "hides them from an org that never used them" do
      expect(described_class.new(event, user:).apply(:payments?)).to eq(false)
      expect(described_class.new(event, user:).apply(:contractors?)).to eq(false)
    end

    it "shows payments but not contractors with only the payments flag" do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)

      expect(described_class.new(event, user:).apply(:payments?)).to eq(true)
      expect(described_class.new(event, user:).apply(:contractors?)).to eq(false)
      expect(Payroll::PositionPolicy.new(event, user:).apply(:new?)).to eq(false)
    end

    it "shows neither with only the contractors flag" do
      Flipper.enable(:contractors_2026_12_29, event)

      expect(described_class.new(event, user:).apply(:payments?)).to eq(false)
      expect(described_class.new(event, user:).apply(:contractors?)).to eq(false)
    end
  end
end
