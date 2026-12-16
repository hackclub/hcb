# frozen_string_literal: true

require "rails_helper"

# Conversion slips the equivalence check has to notice, found by mutating
# converted policies.
RSpec.describe AuthzEquivalence, type: :policy do
  let(:legacy) do
    stub_const("PunditLegacy::EquivalenceFakePolicy", Class.new(ApplicationPolicy) do
      def show? = OrganizerPosition.role_at_least?(user, record, :reader)
      def update? = OrganizerPosition.role_at_least?(user, record, :manager)
    end)
  end

  let(:setup) { AuthzEquivalence::Setup.new(records: ->(event, _user) { { "the org" => event } }) }

  def facade_for(helpers = nil, &rules)
    authz = stub_const("Authz::EquivalenceFakePolicy", Class.new(Authz::ApplicationPolicy, &rules))
    Authz::PunditFacade.for(authz, &helpers)
  end

  def faithful
    facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? }
      define_method(:membership_event) { record }
    end
  end

  # Everything the spec `authz_equivalence` generates would report.
  def problems(current, setup: self.setup, legacy: self.legacy)
    differences = AuthorizationMatrix::PERSONAS.flat_map { |persona| authz_equivalence_differences(legacy, current, persona:, setup:) }
    differences.map { [it.record, it.rule] }.uniq + authz_equivalence_uncovered(legacy, setup:).keys
  end

  it "has nothing to say about a faithful conversion" do
    expect(problems(faithful)).to be_empty
  end

  describe ".same?" do
    it "never matches an allow with anything but an allow" do
      [:deny, "raises NoMethodError"].each do |other|
        expect(described_class.same?(:allow, other)).to be(false)
        expect(described_class.same?(other, :allow)).to be(false)
        expect(described_class.same?(other, :allow, raise_expected: true)).to be(false)
      end
    end

    it "never matches a raise that only Authz makes, or two different raises" do
      expect(described_class.same?(:deny, "raises NoMethodError", raise_expected: true)).to be(false)
      expect(described_class.same?("raises NoMethodError", "raises ArgumentError")).to be(false)
      expect(described_class.same?("raises NoMethodError", "raises ArgumentError", raise_expected: true)).to be(false)
    end
  end

  describe "a raise with Pundit where Authz denies" do
    # Every raise matches Authz's deny, so only the coverage check notices.
    it "still reports a rule that raised for everyone but admins, as it never denied anyone" do
      legacy.define_method(:update?) { user.admin? || record.no_such_method }
      current = facade_for do
        define_method(:show?) { reader? }
        define_method(:update?) { staff?(:write) }
        define_method(:membership_event) { record }
      end

      expect(authz_equivalence_uncovered(legacy, setup:)).to eq(update?: ["allow", "raises NoMethodError"])
      expect(problems(current)).to include(:update?)
    end

    # A constant that stopped resolving when the class moved to PunditLegacy
    # (compact definitions lose the namespace's lexical scope) isn't a refusal
    # the app made: before the move, managers were allowed.
    it "doesn't match when the Pundit copy raises NameError, which the original didn't" do
      legacy.define_method(:update?) do
        next false if user.nil?

        user.admin? || NoLongerResolves.role_at_least?(user, record, :manager)
      end
      current = facade_for do
        define_method(:show?) { reader? }
        define_method(:update?) { staff?(:write) } # managers lost access
        define_method(:membership_event) { record }
      end

      expect(problems(current)).to include(["the org", :update?])
    end

    it "doesn't match a Scope that raised for everyone with one that lets nothing through" do
      legacy.const_set(:Scope, Class.new(ApplicationPolicy::Scope) { def resolve = scope.where(id: NoLongerResolves.all) })
      current = faithful
      current.authz_class.scope_for(:active_record_relation) { |relation| relation.none }

      expect(problems(current)).not_to be_empty
    end
  end

  describe "a Scope" do
    def scoped(legacy_resolve, &authz_scope)
      legacy.const_set(:Scope, Class.new(ApplicationPolicy::Scope) { define_method(:resolve, &legacy_resolve) })
      faithful.tap { it.authz_class.scope_for(:active_record_relation, &authz_scope) }
    end

    it "is reported when it raised for everyone, as nothing was compared, unless the setup opts out" do
      current = scoped(-> { scope.where(id: scope.no_such_method) }) { |relation| relation.none }

      expect(problems(current)).to eq([:resolve])
      expect(authz_equivalence_uncovered(legacy, setup:)).to eq(resolve: ["raises NoMethodError"])

      opted_out = AuthzEquivalence::Setup.new(records: setup.records, uncovered: { resolve: "nobody lists these" })
      expect(problems(current, setup: opted_out)).to be_empty
    end

    it "is accepted when it raised for some and answered for others" do
      current = scoped(-> { user.admin? ? scope : scope.none }) { |relation| staff?(:write) ? relation : relation.none }

      expect(authz_equivalence_uncovered(legacy, setup:)).to be_empty
    end

    it "is reported when no record reached it" do
      scoped(-> { scope }) { |relation| relation }
      classes = AuthzEquivalence::Setup.new(records: ->(_event, _user) { { "any org" => Event } })

      expect(authz_equivalence_uncovered(legacy, setup: classes)).to include(resolve: [])

      opted_out = AuthzEquivalence::Setup.new(records: classes.records, uncovered: { resolve: "nobody lists these" })
      expect(authz_equivalence_uncovered(legacy, setup: opted_out)).to include(resolve: [])
    end

    it "is reported when it raised the same way on both sides, unless the setup expects it" do
      current = scoped(-> { scope.no_such_method }) { |relation| relation.no_such_method }

      expect(problems(current)).to contain_exactly(["Event scope", :resolve], :resolve)

      expected = AuthzEquivalence::Setup.new(records: setup.records, raises: { resolve: "nobody lists these" }, uncovered: { resolve: "nobody lists these" })
      expect(problems(current, setup: expected)).to be_empty
    end

    it "is reported when it raises a NameError on both sides, even where the setup expects a raise" do
      current = scoped(-> { scope.where(id: EquivalenceNoSuchModel.ids) }) { |relation| relation.where(id: EquivalenceNoSuchModel.ids) }
      expected = AuthzEquivalence::Setup.new(records: setup.records, raises: { resolve: "nobody lists these" }, uncovered: { resolve: "nobody lists these" })

      expect(problems(current, setup: expected)).to eq([["Event scope", :resolve]])
      expect(described_class.same?("raises NameError", "raises NameError", raise_expected: true)).to be(false)
    end

    it "reads a NameError of any class as one" do
      expect(described_class.outcome { raise Zeitwerk::NameError, "expected file to define constant" }).to eq("raises NameError")
      expect(described_class.outcome { nil.no_such_method }).to eq("raises NoMethodError")
    end
  end

  describe "asks:" do
    it "reports a rule name the policy doesn't have" do
      asked = AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show? updat?] })

      expect(problems(faithful, setup: asked)).to include(["the org", :updat?])
    end

    it "reports a rule left out for every record" do
      asked = AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show?] })

      expect(authz_equivalence_uncovered(legacy, setup: asked).keys).to eq([:update?])
    end

    it "reports a rule left out for every record even when it's listed in uncovered:" do
      current = facade_for do
        define_method(:show?) { reader? }
        define_method(:update?) { true } # everyone
        define_method(:membership_event) { record }
      end
      asked = AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show?] }, uncovered: { update?: "not asked" })

      expect(problems(current, setup: asked)).not_to be_empty
    end

    it "asks edit? and new? wherever update? and create? are asked, as controllers do" do
      current = facade_for do
        define_method(:show?) { reader? }
        define_method(:update?) { manager? }
        define_method(:edit?) { true } # everyone gets the edit page
        define_method(:membership_event) { record }
      end
      asked = AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show? update?] })

      expect(problems(current, setup: asked)).to include(["the org", :edit?])
    end
  end

  describe "named orgs" do
    it "reports a rule that ignores a flag enabled for one of them" do
      legacy.define_method(:update?) { Flipper.enabled?(:equivalence_fake_flag, record) && OrganizerPosition.role_at_least?(user, record, :manager) }
      orgs = AuthzEquivalence::Setup.new(
        records: setup.records,
        org: { "flag on" => -> { authz_org.tap { Flipper.enable(:equivalence_fake_flag, it) } }, "flag off" => -> { authz_org } }
      )

      expect(problems(faithful, setup: orgs)).to include(["flag off: the org", :update?])
    end

    it "asks each org in the state its own block left, not the last block's" do
      legacy.define_method(:update?) { Flipper.enabled?(:equivalence_fake_flag) && OrganizerPosition.role_at_least?(user, record, :manager) }
      orgs = AuthzEquivalence::Setup.new(
        records: setup.records,
        org: {
          "flag off" => -> { Flipper.disable(:equivalence_fake_flag) && authz_org },
          "flag on"  => -> { Flipper.enable(:equivalence_fake_flag) && authz_org },
        }
      )

      expect(problems(faithful, setup: orgs)).to include(["flag off: the org", :update?])
    end
  end

  describe "named orgs, continued" do
    it "hands the org's name to a records block that takes it, for state tied to the user" do
      legacy.define_method(:update?) { Flipper.enabled?(:equivalence_fake_flag, user) && OrganizerPosition.role_at_least?(user, record, :manager) }
      orgs = AuthzEquivalence::Setup.new(
        records: ->(event, user, org_name) { Flipper.enable(:equivalence_fake_flag, user) if user && org_name == "flag on"; { "the org" => event } },
        org: { "flag on" => -> { authz_org }, "flag off" => -> { authz_org } }
      )

      expect(problems(faithful, setup: orgs)).to contain_exactly(["flag off: the org", :update?], ["flag off: the org", :edit?])
    end

    it "takes the name as an optional argument too" do
      names = []
      orgs = AuthzEquivalence::Setup.new(
        records: proc { |event, _user, org_name = nil| names << org_name; { "the org" => event } },
        org: { "a" => -> { authz_org }, "b" => -> { authz_org } }
      )

      authz_equivalence_differences(legacy, faithful, persona: :member, setup: orgs, surfaces: [:web])
      expect(names).to eq(%w[a b])
    end

    # The Scope is asked about another org's records too, built in the same state.
    context "when the Pundit class has its own Scope" do
      before do
        legacy.const_set(:Scope, Class.new(ApplicationPolicy::Scope) do
          def resolve = scope.where(id: OrganizerPosition.where(user:).select(:event_id))
        end)
      end

      def faithful
        super.tap do |facade|
          facade.authz_class.scope_for(:active_record_relation) { |relation| relation.where(id: OrganizerPosition.where(user:).select(:event_id)) }
        end
      end

      it "reports a facade Scope that lets another org's rows through" do
        leaky = facade_for do
          define_method(:show?) { reader? }
          define_method(:update?) { manager? }
          define_method(:membership_event) { record }
        end.tap { it.authz_class.scope_for(:active_record_relation) { |relation| relation } }

        expect(authz_equivalence_differences(legacy, leaky, persona: :member, setup:, surfaces: [:web]).map { [it.record, it.rule] })
          .to eq([["Event scope", :resolve]])
      end

      it "still asks each org in the state its own block left" do
        legacy.define_method(:update?) { Flipper.enabled?(:equivalence_fake_flag) && OrganizerPosition.role_at_least?(user, record, :manager) }
        orgs = AuthzEquivalence::Setup.new(
          records: setup.records,
          org: {
            "flag on"  => -> { Flipper.enable(:equivalence_fake_flag) && authz_org },
            "flag off" => -> { Flipper.disable(:equivalence_fake_flag) && authz_org },
          }
        )

        expect(problems(faithful, setup: orgs)).to contain_exactly(["flag off: the org", :update?], ["flag off: the org", :edit?])
      end

      it "still hands each org's own name to the records block" do
        names = []
        orgs = AuthzEquivalence::Setup.new(
          records: ->(event, _user, org_name) { names << org_name; { "the org" => event } },
          org: { "a" => -> { authz_org }, "b" => -> { authz_org } }
        )

        authz_equivalence_differences(legacy, faithful, persona: :member, setup: orgs, surfaces: [:web])
        expect(names).to eq(%w[a a b b])
      end
    end
  end

  describe "what the facade's block adds" do
    it "compares permitted_attributes, which decides what a persona may write" do
      legacy.define_method(:permitted_attributes) { user&.admin? ? %i[name plan] : %i[name] }
      current = facade_for(proc { def permitted_attributes = %i[name plan] }) do
        define_method(:show?) { reader? }
        define_method(:update?) { manager? }
        define_method(:membership_event) { record }
      end

      expect(AuthzEquivalence.unanswered(legacy, current)).to be_empty
      expect(problems(current)).to eq([["the org", :permitted_attributes]])
    end

    it "has nothing to say about a helper that answers the same" do
      legacy.define_method(:permitted_attributes) { user&.admin? ? %i[name plan] : %i[name] }
      current = facade_for(proc { def permitted_attributes = user&.admin? ? %i[name plan] : %i[name] }) do
        define_method(:show?) { reader? }
        define_method(:update?) { manager? }
        define_method(:membership_event) { record }
      end

      expect(problems(current)).to be_empty
    end

    it "reports a helper asks: left out for every record" do
      legacy.define_method(:permitted_attributes) { %i[name] }
      current = facade_for(proc { def permitted_attributes = %i[name plan] }) do
        define_method(:show?) { reader? }
        define_method(:update?) { manager? }
        define_method(:membership_event) { record }
      end
      asked = AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show? update?] })

      expect(problems(current, setup: asked)).to eq([:permitted_attributes])
      expect(problems(current, setup: AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show? update? permitted_attributes] })))
        .to eq([["the org", :permitted_attributes]])
    end

    it "reports a helper that raises on both sides, as nothing was compared, unless the setup expects it" do
      legacy.define_method(:permitted_attributes) { record.no_such_method }
      current = facade_for(proc { def permitted_attributes = record.no_such_method }) do
        define_method(:show?) { reader? }
        define_method(:update?) { manager? }
        define_method(:membership_event) { record }
      end

      expect(problems(current)).to eq([["the org", :permitted_attributes]])
      expect(problems(current, setup: AuthzEquivalence::Setup.new(records: setup.records, raises: { permitted_attributes: "orgs have none" }))).to be_empty
    end

    it "leaves out helpers that need arguments, which can't be asked" do
      legacy.class_eval do
        def permitted_attributes = [:name]
        def attributes_for(role) = [role]
      end

      expect(AuthzEquivalence.helpers(legacy)).to eq([:permitted_attributes])
    end

    # Fixed either by refusing such a block in PunditFacade.for or by the
    # check reporting it.
    it "doesn't let the block answer a rule in place of the Authz policy" do
      reported = begin
        current = facade_for(proc { def show? = OrganizerPosition.role_at_least?(user, record, :reader) }) do
          define_method(:show?) { true } # everyone, for Action Policy callers
          define_method(:update?) { manager? }
          define_method(:membership_event) { record }
        end
        expect(Authz::EquivalenceFakePolicy.new(create(:event), user: create(:user)).apply(:show?)).to be(true)
        problems(current).any?
      rescue => e
        e.message.include?("show?")
      end

      expect(reported).to be(true)
    end
  end

  describe "v3 API policies" do
    let(:v3) do
      stub_const("PunditLegacy::Api::EquivalenceFakePolicy", Class.new(Api::ApplicationPolicy) { def show? = record.is_public? })
    end
    let(:orgs) { AuthzEquivalence::Setup.new(records: ->(event, _user) { { "private" => event, "public" => create(:event, is_public: true) } }) }

    def v3_facade(&rules) = Authz::PunditFacade.for(stub_const("Authz::Api::EquivalenceFakePolicy", Class.new(Authz::ApplicationPolicy, &rules)))

    it "passes a faithful conversion, and reports one that lets members read a private org" do
      expect(problems(v3_facade { define_method(:show?) { record.is_public? } }, setup: orgs, legacy: v3)).to be_empty

      leaky = v3_facade do
        define_method(:show?) { record.is_public? || reader? }
        define_method(:membership_event) { record }
      end
      expect(problems(leaky, setup: orgs, legacy: v3)).to eq([["private", :show?]])
    end

    it "needs a public and a private record, as v3 only ever asks signed out" do
      only_private = AuthzEquivalence::Setup.new(records: ->(event, _user) { { "private" => event } })

      expect(authz_equivalence_uncovered(v3, setup: only_private)).to eq(show?: ["deny"])
    end
  end

  # The recipe moves each Pundit class to `class PunditLegacy::X < ::ApplicationPolicy`.
  # These inherit something else today, through the namespace they're written
  # in, so that superclass has to move with them or the copy answers
  # inherited rules (show?, edit?) differently from the original and the
  # equivalence check compares against the wrong thing.
  #
  # Their conversions drop that superclass on purpose: callers ask none of the
  # rules it added (edit? and the application rules), so their PunditLegacy
  # copies inherit ::ApplicationPolicy and each PR says so.
  describe "Pundit policies that don't inherit ApplicationPolicy directly" do
    let(:dir) { Rails.root.join("app/policies").to_s }
    let(:unusual) do
      {
        "Event::AffiliationPolicy" => "Event::ApplicationPolicy",
        "Event::FollowPolicy"      => "Event::ApplicationPolicy",
        "Event::ScopedTagPolicy"   => "Event::ApplicationPolicy",
      }
    end

    it "are these, under PunditLegacy too once they're converted" do
      Rails.autoloaders.main.eager_load_dir(dir)
      own_name = ->(policy) { policy.name.delete_prefix("PunditLegacy::") }
      # Classes other specs stubbed can outlive their constants, so ask safely.
      in_app = ->(name) { Object.const_source_location(name)&.first&.start_with?(dir) rescue false }
      pundit = [ApplicationPolicy, Api::ApplicationPolicy].flat_map(&:descendants).select do |policy|
        policy.name && !policy.respond_to?(:authz_class) && in_app.call(policy.name)
      end

      names = pundit.map(&own_name)
      expected = pundit.to_h do |policy|
        name = own_name.call(policy)
        superclass = unusual[name] unless policy.name.start_with?("PunditLegacy::")
        [name, superclass || (name.start_with?("Api::") ? "Api::ApplicationPolicy" : "ApplicationPolicy")]
      end
      expect(pundit.to_h { |policy| [own_name.call(policy), own_name.call(policy.superclass)] }).to eq(expected)
      expect(names).to include(*unusual.keys)
    end
  end
end
