# frozen_string_literal: true

# Policies live in app/policies, the v3 API's in Api::V3.
# spec/authz/lookup_spec.rb checks each setting.

ActionPolicy.enforce_predicate_rules_naming = true

# Let STI subclasses use their parent's policy. The chain skips Action
# Policy's `policy_class` probes, so a model can't name its own policy.
sti_parent_lookup = lambda do |record, namespace: nil, strict_namespace: false, **|
  klass = if record.is_a?(ActiveRecord::Relation) then record.model
          elsif record.is_a?(Module) then record
          else record.class
          end
  next unless klass.is_a?(Class) && klass < ActiveRecord::Base

  parents = klass.ancestors.grep(Class).drop(1).take_while { it != ApplicationRecord }
  parents.lazy.filter_map do |parent|
    ActionPolicy::LookupChain.send(:lookup_within_namespace, "#{parent.name}Policy", namespace, strict: strict_namespace)
  end.first
end

# Every lookup is top-level, whoever calls it (controllers, policies,
# channels, ActionPolicy.lookup), except an explicit Api::V3, which is strict
# so it never falls back to a top-level policy. Action Policy would otherwise
# start in the caller's namespace and walk up, so a v4 controller
# (Api::V4::…) could find an Api::V3 policy. Wrap any probe added here too.
#
# Api::V3 is a Grape API, whose DSL defines its own `namespace`, the method
# Action Policy walks up with. A strict lookup gains nothing from the walk, so
# it gets a plain module with the same name instead.
policy_namespaces = { "Api::V3" => Module.new { def self.name = "Api::V3" } }.freeze
top_level_or_listed = lambda do |probe|
  lambda do |record, namespace: nil, **options|
    namespace = namespace.is_a?(Module) ? policy_namespaces[namespace.name] : nil
    probe.call(record, **options, namespace:, strict_namespace: true)
  end
end

ActionPolicy::LookupChain.chain = [
  ActionPolicy::LookupChain::SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::CLASSIFY_SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::INFER_FROM_CLASS,
  sti_parent_lookup
].map(&top_level_or_listed)

# The railtie includes Action Policy in ActionController::Base only. Include it
# in ActionController::API too, so its public methods aren't actions of every
# API controller.
ActiveSupport.on_load(:action_controller_api) do
  include ActionPolicy::Controller
end
