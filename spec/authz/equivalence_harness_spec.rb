# frozen_string_literal: true

require "rails_helper"

# The equivalence spec only protects conversions if it notices differences.
RSpec.describe AuthzEquivalence, type: :policy do
  let(:legacy) do
    stub_const("PunditLegacy::EquivalenceFakePolicy", Class.new(ApplicationPolicy) do
      def show? = OrganizerPosition.role_at_least?(user, record, :reader)
      def update? = OrganizerPosition.role_at_least?(user, record, :manager)

      const_set(:Scope, Class.new(ApplicationPolicy::Scope) do
        def resolve = scope.where(id: OrganizerPosition.where(user:).select(:event_id))
      end)
    end)
  end

  def facade_for(&rules)
    authz = stub_const("Authz::EquivalenceFakePolicy", Class.new(Authz::ApplicationPolicy, &rules))
    authz.scope_for(:active_record_relation) { |relation| relation.where(id: OrganizerPosition.where(user:).select(:event_id)) }
    Authz::PunditFacade.for(authz)
  end

  let(:setup) { AuthzEquivalence::Setup.new(records: ->(event, _user) { { "the org" => event } }) }

  def differences(current, persona, surface: :web)
    authz_equivalence_differences(legacy, current, persona:, setup:, surfaces: [surface])
  end

  it "finds nothing when every rule matches" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? }
      define_method(:membership_event) { record }
    end

    expect(differences(current, :member)).to be_empty
    expect(differences(current, :admin, surface: :v4)).to be_empty
  end

  it "reports a rule that answers differently" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { member? }
      define_method(:membership_event) { record }
    end

    # edit? is an alias of update?, so it differs too.
    expect(differences(current, :member)).to contain_exactly(
      AuthzEquivalence::Difference.new(surface: :web, record: "the org", rule: :update?, pundit: :deny, authz: :allow),
      AuthzEquivalence::Difference.new(surface: :web, record: "the org", rule: :edit?, pundit: :deny, authz: :allow)
    )
  end

  it "reports a rule that raises on one side" do
    current = facade_for do
      define_method(:show?) { raise ArgumentError }
      define_method(:update?) { manager? }
      define_method(:membership_event) { record }
    end

    expect(differences(current, :reader).map(&:authz)).to eq(["raises ArgumentError"])
  end

  it "reports a rule that raises the same way on both sides, as nothing was compared" do
    legacy.define_method(:destroy?) { raise NoMethodError }
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? }
      define_method(:destroy?) { raise NoMethodError }
      define_method(:membership_event) { record }
    end

    expect(differences(current, :reader)).to contain_exactly(
      AuthzEquivalence::Difference.new(surface: :web, record: "the org", rule: :destroy?, pundit: "raises NoMethodError", authz: "raises NoMethodError")
    )
  end

  it "accepts a raise on both sides when the setup expects it" do
    legacy.define_method(:destroy?) { raise NoMethodError }
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? }
      define_method(:destroy?) { raise NoMethodError }
      define_method(:membership_event) { record }
    end
    expecting = AuthzEquivalence::Setup.new(records: setup.records, raises: { destroy?: "the org has no such thing" })

    expect(authz_equivalence_differences(legacy, current, persona: :reader, setup: expecting, surfaces: [:web])).to be_empty
  end

  describe ".same?" do
    it "matches a raise with Pundit where Authz denies, as both refuse" do
      expect(described_class.same?("raises NoMethodError", :deny)).to be(true)
    end

    it "doesn't match a raise where the other side allows, or a new raise" do
      expect(described_class.same?("raises NoMethodError", :allow)).to be(false)
      expect(described_class.same?(:deny, "raises NoMethodError")).to be(false)
    end
  end

  it "asks every persona on each named org" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? && !record.demo_mode? }
      define_method(:membership_event) { record }
    end
    orgs = AuthzEquivalence::Setup.new(
      records: setup.records,
      org: { "live" => -> { authz_org }, "demo" => -> { authz_org(demo_mode: true) } }
    )

    expect(authz_equivalence_differences(legacy, current, persona: :manager, setup: orgs, surfaces: [:web]).map(&:record).uniq).to eq(["demo: the org"])
  end

  it "only compares the rules callers ask about a record, when the setup names them" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { member? }
      define_method(:membership_event) { record }
    end
    asked = AuthzEquivalence::Setup.new(records: setup.records, asks: { "the org" => %i[show?] })

    expect(authz_equivalence_differences(legacy, current, persona: :member, setup: asked, surfaces: [:web])).to be_empty
    expect { authz_equivalence_differences(legacy, current, persona: :member, setup: AuthzEquivalence::Setup.new(records: setup.records, asks: { "the ogr" => %i[show?] })) }
      .to raise_error(ArgumentError, /the ogr/)
  end

  it "finds the v3 API's Pundit versions too" do
    v3 = stub_const("PunditLegacy::Api::EquivalenceFakePolicy", Class.new(Api::ApplicationPolicy))

    expect(described_class.legacy_classes).to include(v3)
  end

  it "finds the v3 API's facades too" do
    expect(described_class.facades).to include(Api::InvoicePolicy, LedgerPolicy)
  end

  it "flags a rule that no persona is allowed, or that nobody is denied" do
    legacy.define_method(:nobody?) { false }
    legacy.define_method(:everybody?) { true }

    expect(authz_equivalence_uncovered(legacy, setup:).keys).to contain_exactly(:nobody?, :everybody?)
  end

  it "skips a rule the setup opts out of the coverage check" do
    legacy.define_method(:nobody?) { false }
    opted_out = AuthzEquivalence::Setup.new(records: setup.records, uncovered: { nobody?: "no one may, today" })

    expect(authz_equivalence_uncovered(legacy, setup: opted_out)).to be_empty
  end

  it "reports a rule the Authz policy doesn't define, which then denies" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:membership_event) { record }
    end

    expect(differences(current, :manager).map(&:rule)).to contain_exactly(:update?, :edit?)
  end

  it "reports a scope that lets through different records" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? }
      define_method(:membership_event) { record }
    end
    current.authz_class.scope_for(:active_record_relation) { |relation| relation }

    # A member sees their own org either way; another org's shows the leak.
    expect(differences(current, :member).map(&:rule)).to eq([:resolve])
  end

  it "matches a Pundit scope that raised with an Authz one that lets nothing through" do
    legacy::Scope.class_eval { def resolve = user.admin? ? scope : scope.none }
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { manager? }
      define_method(:membership_event) { record }
    end

    current.authz_class.scope_for(:active_record_relation) { |relation| relation.none }
    expect(differences(current, :signed_out)).to be_empty

    current.authz_class.scope_for(:active_record_relation) { |relation| user ? relation.none : relation }
    expect(differences(current, :signed_out).map(&:rule)).to eq([:resolve])
  end

  it "asks on every surface by default, and says which one differs" do
    current = facade_for do
      define_method(:show?) { reader? }
      define_method(:update?) { api.nil? && manager? }
      define_method(:membership_event) { record }
    end

    surfaces = authz_equivalence_differences(legacy, current, persona: :manager, setup:).map(&:surface)
    expect(surfaces.uniq).to contain_exactly(:v4, :v4_admin, :v4_admin_read, :v4_admin_write)
  end

  describe "rules and methods the facade doesn't forward" do
    before do
      legacy.class_eval do
        def toggle_tag?(tag = nil) = tag.present?
        def can_send?(role:) = role == :manager
        def permitted_attributes = [:name]
      end
    end

    it "only compares rules that can be asked without arguments" do
      expect(AuthzEquivalence.rules(legacy)).to include(:toggle_tag?)
      expect(AuthzEquivalence.rules(legacy)).not_to include(:can_send?)
    end

    it "reports them until the facade answers them with the same parameters" do
      current = facade_for { define_method(:membership_event) { record } }
      expect(AuthzEquivalence.unanswered(legacy, current)).to contain_exactly(:toggle_tag?, :can_send?, :permitted_attributes)

      current.class_eval do
        def toggle_tag?(tag = nil) = true
        def can_send?(role:) = true
        def permitted_attributes = [:name]
      end
      expect(AuthzEquivalence.unanswered(legacy, current)).to be_empty

      current.class_eval { def toggle_tag? = true }
      expect(AuthzEquivalence.unanswered(legacy, current)).to eq([:toggle_tag?])
    end
  end

  describe "default records" do
    it "uses the org for an org's policy, and a record on the org for a model that belongs to one" do
      event = create(:event)

      expect(send(:authz_equivalence_default_records, stub_const("PunditLegacy::EventPolicy", Class.new(ApplicationPolicy)), event)).to eq("the org" => event)
      expect(send(:authz_equivalence_default_records, PunditLegacy::PaymentRecipientPolicy, event).values.map(&:event)).to eq([event])
    end

    it "refuses to guess for a model that doesn't belong to an org" do
      legacy = stub_const("PunditLegacy::UserPolicy", Class.new(ApplicationPolicy))

      expect { send(:authz_equivalence_default_records, legacy, create(:event)) }.to raise_error(ArgumentError, /pass records to authz_equivalence for UserPolicy/)
    end
  end

  describe ".recipe_problem" do
    before { legacy }

    it "catches a policy still pointing at Pundit" do
      stub_const("EquivalenceFakePolicy", Class.new(ApplicationPolicy))

      expect(described_class.recipe_problem("EquivalenceFakePolicy")).to match(/still a Pundit class/)
    end

    it "catches a facade without its Pundit version" do
      stub_const("OtherFakePolicy", facade_for { nil })

      expect(described_class.recipe_problem("OtherFakePolicy")).to match(/no PunditLegacy::OtherFakePolicy/)
    end

    it "catches a conversion without its own spec" do
      stub_const("EquivalenceFakePolicy", facade_for { nil })

      expect(described_class.recipe_problem("EquivalenceFakePolicy")).to match(/no spec\/authz\/equivalence\/equivalence_fake_policy_spec.rb/)
    end

    it "passes a finished one" do
      expect(described_class.recipe_problem("LedgerPolicy")).to be_nil
    end
  end
end
