# frozen_string_literal: true

# Lets Pundit and Action Policy run side by side while policies move to
# app/policies/authz. spec/authz/coexistence_spec.rb checks each setting.

ActionPolicy.enforce_predicate_rules_naming = true

# Skip Pundit's `policy_class` hook, and let STI subclasses use their parent's
# policy.
sti_parent_lookup = lambda do |record, namespace: nil, strict_namespace: false, **|
  klass = record.is_a?(Module) ? record : record.class
  next unless klass.is_a?(Class) && klass < ActiveRecord::Base

  parents = klass.ancestors.grep(Class).drop(1).take_while { it != ApplicationRecord }
  parents.lazy.filter_map do |parent|
    ActionPolicy::LookupChain.send(:lookup_within_namespace, "#{parent.name}Policy", namespace, strict: strict_namespace)
  end.first
end

ActionPolicy::LookupChain.chain = [
  ActionPolicy::LookupChain::SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::CLASSIFY_SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::INFER_FROM_CLASS,
  sti_parent_lookup
]

# Action Policy sets Relation#policy_class to nil, which breaks Pundit's
# policy_scope. Answer what Pundit would find.
ActiveSupport.on_load(:active_record) do
  ActiveRecord::Relation.prepend(Module.new do
    def policy_class = Pundit::PolicyFinder.new(klass).policy
  end)
end
