# frozen_string_literal: true

# Checks that a policy converted to Authz answers every rule exactly as its
# Pundit version did. See spec/authz/equivalence_spec.rb.
#
# Converting a policy:
#
#   1. Move the Pundit class, unchanged, to app/policies/pundit_legacy/ as
#      PunditLegacy::XPolicy.
#   2. Write Authz::XPolicy.
#   3. Point callers at it: `XPolicy = Authz::PunditFacade.for(Authz::XPolicy)`.
#
# The spec then asks both classes every rule, for every persona, on the web
# and in v4 with and without admin scopes, about the records below, and
# fails on any difference. Rules are asked through the facade, so it checks
# what callers get.
#
# Records default to one built from the model's factory, on the persona's org.
# Register more when a rule depends on the record's state or owner:
#
#   AuthzEquivalence.records "LedgerPolicy", org: -> { ... } do |event, user|
#     { "org ledger" => event.ledger, "card grant ledger" => ... }
#   end
#
# A rule that raises on both sides counts as a difference: nothing was
# compared. If it's meant to raise for these records, say so with
# `raises: { rule?: "why" }`.
#
# Each rule the Pundit class defines itself must allow someone and deny
# someone across the personas, or the records never reach what it checks.
# Opt a rule out with `uncovered: { rule?: "why" }`.
module AuthzEquivalence
  # v4 token scopes per surface; nil is the web.
  SURFACES = {
    web: nil,
    v4: "read write",
    v4_admin: "read write admin:read admin:write",
    # One admin level without the other, so a rule checking the wrong level shows.
    v4_admin_read: "read write admin:read",
    v4_admin_write: "read write admin:write",
  }.freeze

  Difference = Data.define(:record, :rule, :pundit, :authz)
  Setup = Data.define(:records, :org, :raises, :uncovered) do
    def initialize(records:, org: nil, raises: {}, uncovered: {}) = super
  end

  # Surfaces the coverage check asks on: one with and one without staff powers.
  COVERAGE_SURFACES = %i[web v4_admin].freeze

  @setups = {}

  class << self
    def records(policy_name, org: nil, raises: {}, uncovered: {}, &records)
      @setups[policy_name] = Setup.new(records:, org:, raises:, uncovered:)
    end

    def setup_for(policy_name) = @setups[policy_name]

    # [PunditLegacy::XPolicy, XPolicy] for every converted policy.
    def pairs
      dir = Rails.root.join("app/policies/pundit_legacy")
      Rails.autoloaders.main.eager_load_dir(dir.to_s) if dir.exist?
      ::ApplicationPolicy.descendants
                         .select { it.name&.start_with?("PunditLegacy::") }
                         .sort_by(&:name)
                         .map { [it, it.name.delete_prefix("PunditLegacy::").constantize] }
    end

    # Rules a Pundit class answers: its own and ApplicationPolicy's.
    def rules(policy_class)
      policy_class.public_instance_methods.select { it.end_with?("?") } - Object.public_instance_methods
    end

    # Rules a Pundit class defines itself, which the coverage check asks about.
    def own_rules(policy_class)
      policy_class.public_instance_methods(false).select { it.end_with?("?") }
    end

    def raised?(outcome) = outcome.is_a?(String)

    # :allow, :deny or "raises SomeError".
    def outcome
      yield ? :allow : :deny
    rescue => e
      "raises #{e.class}"
    end

    def report(differences)
      lines = differences.map do |d|
        if d.pundit == d.authz
          "  #{d.record}: #{d.rule} #{d.pundit} on both sides, so nothing was compared (or list it in raises:)"
        else
          "  #{d.record}: #{d.rule} was #{d.pundit} with Pundit, #{d.authz} with Authz"
        end
      end
      "Authz answers differently:\n#{lines.join("\n")}"
    end

  end

  module Helpers
    # Every rule (and the Scope, if the Pundit class has its own) where the
    # two classes answer differently for `persona` on `surface`.
    def authz_equivalence_differences(legacy, current, persona:, surface:, setup: AuthzEquivalence.setup_for(current.name))
      context, records = authz_equivalence_build(legacy, persona:, surface:, setup:)
      expected_raises = setup&.raises || {}

      differences = records.flat_map do |label, record|
        AuthzEquivalence.rules(legacy).filter_map do |rule|
          pundit = AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) }
          authz = AuthzEquivalence.outcome { current.new(context, record).public_send(rule) }
          both_raised = pundit == authz && AuthzEquivalence.raised?(pundit) && !expected_raises.key?(rule)
          AuthzEquivalence::Difference.new(record: label, rule:, pundit:, authz:) if pundit != authz || both_raised
        end
      end

      differences + authz_equivalence_scope_differences(legacy, current, context, records.values)
    end

    # Rules the Pundit class defines itself that never allow, or never deny,
    # anyone across the personas: the records don't reach what they check.
    def authz_equivalence_uncovered(legacy, setup: AuthzEquivalence.setup_for(legacy.name.delete_prefix("PunditLegacy::")))
      rules = AuthzEquivalence.own_rules(legacy) - (setup&.uncovered || {}).keys
      seen = rules.index_with { Set.new }

      AuthzEquivalence::COVERAGE_SURFACES.product(AuthorizationMatrix::PERSONAS).each do |surface, persona|
        context, records = authz_equivalence_build(legacy, persona:, surface:, setup:)
        records.each_value do |record|
          rules.each { |rule| seen[rule] << AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) } }
        end
      end

      seen.reject { |_rule, outcomes| outcomes.include?(:allow) && outcomes.include?(:deny) }
          .transform_values { it.to_a.map(&:to_s).sort }
    end

    private

    def authz_equivalence_build(legacy, persona:, surface:, setup:)
      event = setup&.org ? instance_exec(&setup.org) : authz_org
      user = authz_user(persona, event)
      scopes = AuthzEquivalence::SURFACES.fetch(surface)
      context = scopes ? authz_v4_context(user, scopes:) : user
      records = setup ? instance_exec(event, user, &setup.records) : authz_equivalence_default_records(legacy, event)
      [context, records]
    end

    def authz_equivalence_default_records(legacy, event)
      model = legacy.name.delete_prefix("PunditLegacy::").delete_suffix("Policy").constantize
      return { "the org" => event } if model <= ::Event

      factory = model.model_name.singular.to_sym
      unless FactoryBot.factories.registered?(factory)
        raise ArgumentError, "no #{factory} factory: register records with AuthzEquivalence.records #{legacy.name.delete_prefix("PunditLegacy::").inspect}"
      end

      attributes = model.reflect_on_association(:event) ? { event: } : {}
      { factory.to_s.tr("_", " ") => create(factory, **attributes) }
    end

    # Compares what each Scope lets through from the records built above.
    def authz_equivalence_scope_differences(legacy, current, context, records)
      return [] unless legacy.const_defined?(:Scope, false)

      relation = records.first.class.where(id: records.map(&:id))
      pundit, authz = [legacy, current].map do |policy|
        policy::Scope.new(context, relation).resolve.ids.sort
      rescue => e
        "raises #{e.class}"
      end
      return [] if pundit == authz

      [AuthzEquivalence::Difference.new(record: "Scope", rule: :resolve, pundit:, authz:)]
    end
  end
end

RSpec.configure do |config|
  config.include AuthzEquivalence::Helpers, type: :policy
end
