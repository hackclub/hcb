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

  let(:setup) { AuthzEquivalence::Setup.new(records: ->(event, _user) { { "the org" => event } }, org: nil) }

  def differences(current, persona, surface: :web)
    authz_equivalence_differences(legacy, current, persona:, surface:, setup:)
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
      AuthzEquivalence::Difference.new(record: "the org", rule: :update?, pundit: :deny, authz: :allow),
      AuthzEquivalence::Difference.new(record: "the org", rule: :edit?, pundit: :deny, authz: :allow)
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

    expect(differences(current, :outsider).map(&:rule)).to eq([:resolve])
  end
end
