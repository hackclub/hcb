# frozen_string_literal: true

# Checks that a policy converted to Authz answers every rule exactly as its
# Pundit version did.
#
# Converting a policy:
#
#   1. Move the Pundit class, unchanged, to app/policies/pundit_legacy/ as
#      `class PunditLegacy::XPolicy < ::ApplicationPolicy`.
#   2. Write `class Authz::XPolicy < Authz::ApplicationPolicy`.
#
#   Both are defined compactly, not inside `module PunditLegacy` or `module
#   Authz`, so a model name in them (OrganizerPosition, Event) means the app's
#   model even once Authz::OrganizerPosition exists as a namespace.
#
#   3. Point callers at it: `XPolicy = Authz::PunditFacade.for(Authz::XPolicy)`.
#      A v3 API policy adds `base: Api::ApplicationPolicy`, the class its
#      Pundit version inherited.
#   4. Add spec/authz/equivalence/x_policy_spec.rb:
#
#        RSpec.describe XPolicy, type: :policy do
#          authz_equivalence
#        end
#
# The spec asks both classes every rule, for every persona, on the web and in
# v4 with and without admin scopes, and fails on any difference. Rules are
# asked through the facade, so it checks what callers get.
# spec/authz/equivalence_spec.rb checks that no step was skipped.
#
# Records default to the org itself for EventPolicy, or one built from the
# model's factory on the persona's org for a model that belongs to an event.
# Anything else, and any rule that depends on the record's state or owner,
# needs its own records:
#
#   authz_equivalence org: -> { authz_org(:with_positive_balance) } do |event, user|
#     { "org ledger" => event.ledger, "card grant ledger" => ... }
#   end
#
# Rules that depend on a feature flag or other org-wide state need each state
# built. Name each org, and every persona is asked on each:
#
#   authz_equivalence org: {
#     "flag on"  => -> { authz_org.tap { Flipper.enable(:some_flag, it) } },
#     "flag off" => -> { authz_org },
#   }
#
# Each org is built, and asked about, before the next. Tie state to the org
# where possible: anything a block sets for everyone stays set for the orgs
# after it. For state tied to the user, take the org's name as the records
# block's third argument: `do |event, user, org_name|`.
#
# Records can be a class, for rules asked as `authorize Model`, or nil.
# A policy that callers also reach through `policy_class:` with another kind
# of record (TagPolicy asked about an Event) needs those records too. Where
# callers ask only some rules about a record, name them, so rules never asked
# about it aren't compared:
#
#   authz_equivalence(asks: { "the org" => %i[create?] }) { |event| { "the org" => event, ... } }
#
# A rule that raises on both sides counts as a difference: nothing was
# compared. If it's meant to raise for these records, say so with
# `raises: { rule?: "why" }`. A rule that raised with Pundit and denies with
# Authz (`user.admin?` for a signed-out visitor) matches: both refuse. So
# does a Scope that raised with Pundit and lets nothing through with Authz.
# A NameError doesn't: it means the PunditLegacy copy names a constant that
# no longer resolves, so it no longer answers as the original did.
#
# A Scope has to be asked about some record, and answer without raising for
# someone, or nothing was compared (opt out with `uncovered: { resolve:
# "why" }`). A Scope that raises the same way on both sides is a difference
# too, unless `raises: { resolve: "why" }` expects it.
#
# Asking `update?` or `create?` about a record also asks `edit?` or `new?`,
# as controllers do.
#
# Each rule the Pundit class defines itself must allow someone and deny
# someone across the personas, or the records never reach what it checks.
# Opt a rule out with `uncovered: { rule?: "why" }`. A rule `asks:` leaves out
# for every record is reported either way: nothing compares it.
#
# The facade doesn't forward rules that need arguments or other public
# methods such as `permitted_attributes`, so the spec fails until they're
# written on the facade by hand, taking the same arguments. The other public
# methods that take no arguments are then compared like rules, by what they
# return. Rules that need arguments aren't compared: give them a rule_matrix.
#
# The facade defines a Scope when its base has one (ApplicationPolicy does,
# Api::ApplicationPolicy doesn't). A Pundit class without its own Scope
# inherited ApplicationPolicy::Scope; check its callers before converting it.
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

  # Surfaces the coverage check asks on: one with and one without staff powers.
  COVERAGE_SURFACES = %i[web v4_admin].freeze

  # Rules controllers ask alongside these, through ApplicationPolicy's aliases.
  ASKED_ALONGSIDE = { update?: :edit?, create?: :new? }.freeze

  Difference = Data.define(:surface, :record, :rule, :pundit, :authz)
  Setup = Data.define(:records, :org, :raises, :uncovered, :asks) do
    def initialize(records: nil, org: nil, raises: {}, uncovered: {}, asks: {}) = super
  end

  class << self
    def legacy_for(current) = "PunditLegacy::#{current.name}".safe_constantize

    # Every PunditLegacy::XPolicy, including the v3 API's (PunditLegacy::Api::XPolicy).
    def legacy_classes
      dir = Rails.root.join("app/policies/pundit_legacy")
      Rails.autoloaders.main.eager_load_dir(dir.to_s) if dir.exist?
      [::ApplicationPolicy, ::Api::ApplicationPolicy].flat_map(&:descendants)
                                                     .select { it.name&.start_with?("PunditLegacy::") }
    end

    # Every facade app/policies defines.
    def facades
      dir = Rails.root.join("app/policies").to_s
      Rails.autoloaders.main.eager_load_dir(dir)
      [::ApplicationPolicy, ::Api::ApplicationPolicy].flat_map(&:descendants).select do |policy|
        policy.respond_to?(:authz_class) && policy.name && source_file(policy.name)&.start_with?(dir)
      end
    end

    # The names of every policy that's been started on: it has a
    # PunditLegacy class or a facade.
    def converted_names
      (legacy_classes.map { it.name.delete_prefix("PunditLegacy::") } + facades.map(&:name)).uniq.sort
    end

    def spec_path(name) = Rails.root.join("spec/authz/equivalence/#{name.underscore}_spec.rb")

    # The step of the conversion `name` skipped, or nil.
    def recipe_problem(name)
      current = name.safe_constantize
      if "PunditLegacy::#{name}".safe_constantize.nil?
        "no PunditLegacy::#{name}: move the Pundit class there unchanged"
      elsif !current.respond_to?(:authz_class)
        base = ", base: Api::ApplicationPolicy" if name.start_with?("Api::")
        "#{name} is still a Pundit class: point it at Authz::PunditFacade.for(Authz::#{name}#{base})"
      elsif !spec_path(name).exist?
        "no #{spec_path(name).relative_path_from(Rails.root)}: add one that calls authz_equivalence"
      elsif (nested = ["PunditLegacy::#{name}", current.authz_class.name].reject { compact?(it) }).any?
        "define #{nested.join(" and ")} as `class #{nested.first} < ...`, not inside a module"
      end
    end

    # Whether the class is defined as `class A::B::XPolicy`, so names in it
    # resolve from the top level rather than inside A. Reads the file the
    # autoloader expects it in: once a spec's stub_const of the class is
    # undone, const_source_location points at rspec-mocks instead.
    def compact?(name)
      path = Rails.root.join("app/policies/#{name.underscore}.rb")
      path.exist? && path.read.match?(/^class #{Regexp.escape(name)} </)
    end

    # Rules a Pundit class answers, its own and ApplicationPolicy's, that can
    # be asked without arguments.
    def rules(policy_class)
      (policy_class.public_instance_methods.select { it.end_with?("?") } - Object.public_instance_methods)
        .select { policy_class.instance_method(it).parameters.none? { |kind, _| kind.in?(%i[req keyreq]) } }
    end

    # Rules a Pundit class defines itself, which the coverage check asks about.
    def own_rules(policy_class) = rules(policy_class) & policy_class.public_instance_methods(false)

    # Other public methods the Pundit class defines itself that can be called
    # without arguments (permitted_attributes), compared by what they return.
    def helpers(policy_class)
      (policy_class.public_instance_methods(false) - rules(policy_class)).reject { it.end_with?("?") }
                                                                         .select { policy_class.instance_method(it).parameters.none? { |kind, _| kind.in?(%i[req keyreq]) } }
    end

    # Public methods the Pundit class defines that the facade doesn't answer
    # with the same parameters: rules that take arguments, permitted_attributes.
    def unanswered(legacy, current)
      legacy.public_instance_methods(false).reject do |name|
        current.public_method_defined?(name) &&
          parameter_kinds(current, name) == parameter_kinds(legacy, name)
      end
    end

    # :allow, :deny or "raises SomeError".
    def outcome
      yield ? :allow : :deny
    rescue => e
      raise_outcome(e)
    end

    # What a helper returned, or "raises SomeError".
    def answer
      yield
    rescue => e
      raise_outcome(e)
    end

    # "raises SomeError". Every NameError but a NoMethodError reads as
    # NameError, whatever its class, as none of them is the app refusing.
    def raise_outcome(error)
      "raises #{error.is_a?(NameError) && !error.is_a?(NoMethodError) ? NameError : error.class}"
    end

    def raised?(outcome) = outcome.is_a?(String) && outcome.start_with?("raises ")

    # Whether a Pundit raise refused the caller. A NameError is a broken
    # PunditLegacy copy rather than a refusal the app made.
    def refused?(outcome) = raised?(outcome) && outcome != "raises NameError"

    # Whether Authz answered as Pundit did. Pundit refusing by raising where
    # Authz denies counts: both refuse. Raising on both sides only counts when
    # expected.
    def same?(pundit, authz, raise_expected: false)
      return alike?(pundit, raise_expected:) if pundit == authz

      refused?(pundit) && authz == :deny
    end

    # Whether answers that are equal on both sides compared anything. A raise
    # on both sides only counts when expected, and never a NameError.
    def alike?(outcome, raise_expected: false) = raise_expected ? !raised?(outcome) || refused?(outcome) : !raised?(outcome)

    # The rules `asks:` names, plus those controllers ask alongside them where
    # the Pundit class answers them through ApplicationPolicy's alias. A class
    # that writes its own new? or edit? names it in asks: when it applies.
    def asked_alongside(rules, legacy)
      alongside = rules.filter_map { ASKED_ALONGSIDE[it] }.select do |rule|
        legacy.public_method_defined?(rule) && legacy.instance_method(rule).owner == ::ApplicationPolicy
      end
      rules | alongside
    end

    def report(differences)
      lines = differences.map do |d|
        if d.pundit == d.authz
          "  #{d.surface}, #{d.record}: #{d.rule} #{d.pundit} on both sides, so nothing was compared (or list it in raises:)"
        else
          "  #{d.surface}, #{d.record}: #{d.rule} was #{d.pundit} with Pundit, #{d.authz} with Authz"
        end
      end
      "Authz answers differently:\n#{lines.join("\n")}"
    end

    private

    def parameter_kinds(policy_class, name) = policy_class.instance_method(name).parameters.map(&:first)

    # Nil for a class a spec stubbed whose namespace is gone again.
    def source_file(name)
      Object.const_source_location(name)&.first
    rescue NameError
      nil
    end

  end

  module Helpers
    # Every rule (and the Scope, if the Pundit class has its own) where the
    # two classes answer differently for `persona`. Builds the org, persona
    # and records once, then asks on each surface.
    def authz_equivalence_differences(legacy, current, persona:, setup: AuthzEquivalence::Setup.new, surfaces: AuthzEquivalence::SURFACES.keys)
      authz_equivalence_build(legacy, persona:, setup:).flat_map do |user, records, asked, elsewhere|
        scoped = legacy.const_defined?(:Scope, false) ? records.values + elsewhere : []

        surfaces.flat_map do |surface|
          context = authz_equivalence_context(user, surface)
          differences = records.flat_map do |label, record|
            rules, helpers = authz_equivalence_asked(legacy, asked, label)
            rules.filter_map do |rule|
              pundit = AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) }
              authz = AuthzEquivalence.outcome { current.new(context, record).public_send(rule) }
              next if AuthzEquivalence.same?(pundit, authz, raise_expected: setup.raises.key?(rule))

              AuthzEquivalence::Difference.new(surface:, record: label, rule:, pundit:, authz:)
            end + helpers.filter_map do |helper|
              pundit = AuthzEquivalence.answer { legacy.new(context, record).public_send(helper) }
              authz = AuthzEquivalence.answer { current.new(context, record).public_send(helper) }
              next if pundit == authz && AuthzEquivalence.alike?(pundit, raise_expected: setup.raises.key?(helper))

              AuthzEquivalence::Difference.new(surface:, record: label, rule: helper, pundit:, authz:)
            end
          end
          differences + authz_equivalence_scope_differences(legacy, current, surface, context, scoped, raise_expected: setup.raises.key?(:resolve))
        end
      end.to_a
    end

    # Rules the Pundit class defines itself that never allow, or never deny,
    # anyone across the personas: the records don't reach what they check.
    # A rule listed in uncovered: is still reported if it was never asked.
    def authz_equivalence_uncovered(legacy, setup: AuthzEquivalence::Setup.new)
      rules = AuthzEquivalence.own_rules(legacy)
      seen = rules.index_with { Set.new }
      asked_helpers = AuthzEquivalence.helpers(legacy).index_with { false }
      own_scope = legacy.const_defined?(:Scope, false)
      scopes = Set.new

      AuthorizationMatrix::PERSONAS.each do |persona|
        authz_equivalence_build(legacy, persona:, setup:, elsewhere: false).each do |user, records, asked|
          AuthzEquivalence::COVERAGE_SURFACES.each do |surface|
            context = authz_equivalence_context(user, surface)
            records.each do |label, record|
              asked_rules, helpers = authz_equivalence_asked(legacy, asked, label)
              helpers.each { asked_helpers[it] = true }
              (rules & asked_rules).each do |rule|
                seen[rule] << AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) }
              end
            end
            scopes.merge(authz_equivalence_scope_outcomes(legacy, context, records.values)) if own_scope
          end
        end
      end

      uncovered = seen.reject { |rule, outcomes| (outcomes.include?(:allow) && outcomes.include?(:deny)) || (setup.uncovered.key?(rule) && outcomes.any?) }
                      .transform_values { it.to_a.map(&:to_s).sort }
      asked_helpers.each { |helper, asked| uncovered[helper] = [] unless asked }
      # A Scope that no record reached, or that raised for everyone, compared nothing.
      # uncovered: { resolve: } accepts the raising, never no record reaching it.
      uncovered[:resolve] = scopes.to_a.sort if own_scope && scopes.all? { AuthzEquivalence.raised?(it) } && (scopes.empty? || !setup.uncovered.key?(:resolve))
      uncovered
    end

    private

    # [user, records, the rules asked about each record, the same records on
    # another org] on each named org, records labelled with the org's name.
    # Lazy, so each org is asked about before the next is built.
    def authz_equivalence_build(legacy, persona:, setup:, elsewhere: true)
      authz_equivalence_orgs(setup).lazy.map do |name, org|
        event = instance_exec(&org)
        user = authz_user(persona, event)
        records = authz_equivalence_records(legacy, user, setup, event, name)
        unknown = setup.asks.keys - records.keys
        raise ArgumentError, "asks: names no record #{unknown.join(", ")}" if unknown.any? && (persona != :signed_out)

        label = ->(key) { name ? "#{name}: #{key}" : key }
        asked = setup.asks.to_h { |key, rules| [label.call(key), AuthzEquivalence.asked_alongside(rules, legacy)] }
        # The same records on an org the persona has nothing to do with, in
        # the same state, so a scope that lets other orgs' rows through shows
        # for members too.
        other = elsewhere && legacy.const_defined?(:Scope, false) ? authz_equivalence_records(legacy, user, setup, instance_exec(&org), name).values : []

        [user, records.transform_keys(&label), asked, other]
      end
    end

    def authz_equivalence_orgs(setup)
      case setup.org
      when Hash then setup.org
      when nil then { nil => -> { authz_org } }
      else { nil => setup.org }
      end
    end

    def authz_equivalence_records(legacy, user, setup, event, org_name)
      return authz_equivalence_default_records(legacy, event) unless setup.records

      # The org's name only for a block that takes it: a lambda is strict about
      # its arguments. Keyword parameters don't count.
      kinds = setup.records.parameters.map(&:first)
      takes_name = kinds.include?(:rest) || kinds.count { it.in?(%i[req opt]) } >= 3
      takes_name ? instance_exec(event, user, org_name, &setup.records) : instance_exec(event, user, &setup.records)
    end

    # The rules and helpers to ask about the record labelled `label`.
    def authz_equivalence_asked(legacy, asked, label)
      helpers = AuthzEquivalence.helpers(legacy)
      return [AuthzEquivalence.rules(legacy), helpers] unless asked.key?(label)

      [asked.fetch(label) - helpers, asked.fetch(label) & helpers]
    end

    def authz_equivalence_context(user, surface)
      scopes = AuthzEquivalence::SURFACES.fetch(surface)
      scopes ? authz_v4_context(user, scopes:) : user
    end

    # Only where the record's org is plain to see. Built any other way, it
    # could land on an org none of the personas belong to.
    def authz_equivalence_default_records(legacy, event)
      name = legacy.name.delete_prefix("PunditLegacy::")
      model = name.delete_suffix("Policy").safe_constantize
      return { "the org" => event } if model.is_a?(Class) && model <= ::Event

      factory = model.respond_to?(:model_name) && model.model_name.singular.to_sym
      unless factory && model.reflect_on_association(:event)&.macro == :belongs_to && FactoryBot.factories.registered?(factory)
        raise ArgumentError, "pass records to authz_equivalence for #{name}: its records don't belong to an org directly"
      end

      { factory.to_s.tr("_", " ") => create(factory, event:) }
    end

    # One relation per model in `records`, holding just those rows.
    def authz_equivalence_relations(records)
      records.grep(ActiveRecord::Base).group_by(&:class).map { |model, rows| model.where(id: rows.map(&:id)) }
    end

    # The ids `policy`'s Scope lets through from `relation`, or "raises SomeError".
    def authz_equivalence_scope_answer(policy, context, relation)
      policy::Scope.new(context, relation).resolve.ids.sort
    rescue => e
      AuthzEquivalence.raise_outcome(e)
    end

    # What the Pundit Scope did for each model in `records`: "rows" or "raises SomeError".
    def authz_equivalence_scope_outcomes(legacy, context, records)
      authz_equivalence_relations(records).map do |relation|
        answer = authz_equivalence_scope_answer(legacy, context, relation)
        AuthzEquivalence.raised?(answer) ? answer : "rows"
      end
    end

    # Compares what each Scope lets through from `records`, one relation per model.
    def authz_equivalence_scope_differences(legacy, current, surface, context, records, raise_expected: false)
      authz_equivalence_relations(records).filter_map do |relation|
        pundit, authz = [legacy, current].map { authz_equivalence_scope_answer(it, context, relation) }
        # A Scope that refused by raising let nothing through, so Authz letting
        # nothing through matches. Raising on both sides only counts when expected.
        next if (pundit == authz && AuthzEquivalence.alike?(pundit, raise_expected:)) || (AuthzEquivalence.refused?(pundit) && authz == [])

        AuthzEquivalence::Difference.new(surface:, record: "#{relation.model.name} scope", rule: :resolve, pundit:, authz:)
      end
    end
  end

  module DSL
    # The equivalence examples for the facade under test. See the top of this file.
    def authz_equivalence(org: nil, raises: {}, uncovered: {}, asks: {}, &records)
      current = described_class
      legacy = AuthzEquivalence.legacy_for(current)
      setup = AuthzEquivalence::Setup.new(records:, org:, raises:, uncovered:, asks:)

      unless legacy && current.respond_to?(:authz_class)
        it("is a finished conversion") { expect(AuthzEquivalence.recipe_problem(current.name)).to be_nil }
        return
      end

      it "answers every rule the Pundit version did" do
        missing = AuthzEquivalence.rules(legacy) - AuthzEquivalence.rules(current)
        expect(missing).to be_empty, "#{current.name} doesn't answer #{missing.join(", ")}"
      end

      # So the facade has the same default rules and Scope, or the same lack of them.
      it "inherits the class the Pundit version did" do
        expect(current.superclass).to eq(legacy.superclass), "pass `base: #{legacy.superclass}` to Authz::PunditFacade.for"
      end

      it "answers the Pundit version's other public methods, taking the same arguments" do
        unanswered = AuthzEquivalence.unanswered(legacy, current)
        expect(unanswered).to be_empty, "write #{unanswered.join(", ")} on the facade by hand: it only forwards rules without arguments"
      end

      it "has records where each of its rules allows someone and denies someone" do
        uncovered = authz_equivalence_uncovered(legacy, setup:)
        described = uncovered.map { |rule, seen| seen.empty? ? "#{rule} is never asked (no record reaches it, or asks: leaves it out for every record)" : "#{rule} only #{seen.join(", ")}" }
        expect(uncovered).to be_empty, "add records that reach these rules (or list them in uncovered:): #{described.join("; ")}"
      end

      AuthorizationMatrix::PERSONAS.each do |persona|
        it "answers like Pundit for #{persona.to_s.tr("_", " ")}, on every surface" do
          differences = authz_equivalence_differences(legacy, current, persona:, setup:)
          expect(differences).to be_empty, AuthzEquivalence.report(differences)
        end
      end
    end
  end
end

RSpec.configure do |config|
  config.include AuthzEquivalence::Helpers, type: :policy
  config.extend AuthzEquivalence::DSL, type: :policy
end
